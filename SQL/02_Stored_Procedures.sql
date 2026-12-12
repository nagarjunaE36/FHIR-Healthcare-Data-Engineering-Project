
/*
============================================================
Project : FHIR_Synapx
File    : 02_Stored_Procedures.sql
Purpose : Create or update stored procedures used by the
          FHIR ingestion and transformation pipelines.

Prerequisite:
  01_Create_Schemas_And_Tables.sql

Procedures:
  1. dbo.usp_Insert_FHIR_Bundle
  2. dbo.usp_Load_FHIR_Staging
  3. dbo.usp_Update_FHIR_Watermark
  4. cleaned.usp_Load_FHIR_Resource
============================================================
*/

------------------------------------------------------------
-- 1. INSERT FHIR BUNDLE INTO STAGING
------------------------------------------------------------

CREATE OR ALTER PROCEDURE dbo.usp_Insert_FHIR_Bundle
(
    @ResourceName VARCHAR(50),
    @RawBundleJSON NVARCHAR(MAX),
    @ExtractionTimestamp DATETIME2,
    @ApiUrlOrParams NVARCHAR(2000),
    @SourceFile NVARCHAR(1000),
    @RunId VARCHAR(100)
)
AS
BEGIN
    SET NOCOUNT ON;

    IF @RawBundleJSON IS NULL
       OR ISJSON(@RawBundleJSON) <> 1
    BEGIN
        ;THROW 50001, 'Invalid or empty FHIR Bundle JSON.', 1;
    END;

    IF JSON_VALUE(@RawBundleJSON, '$.resourceType') <> 'Bundle'
    BEGIN
        ;THROW 50002, 'JSON document is not a FHIR Bundle.', 1;
    END;

    INSERT INTO dbo.FHIR_Bundle_Staging
    (
        ResourceName,
        RawBundleJSON,
        ExtractionTimestamp,
        ApiUrlOrParams,
        SourceFile,
        RunId
    )
    VALUES
    (
        @ResourceName,
        @RawBundleJSON,
        @ExtractionTimestamp,
        @ApiUrlOrParams,
        @SourceFile,
        @RunId
    );
END;
GO


------------------------------------------------------------
-- 2. LOAD INDIVIDUAL FHIR RESOURCES INTO RAW STAGING
------------------------------------------------------------

CREATE OR ALTER PROCEDURE dbo.usp_Load_FHIR_Staging
(
    @ResourceName VARCHAR(50),
    @RunId VARCHAR(100),
    @ExtractionCutoff DATETIME2
)
AS
BEGIN
    SET NOCOUNT ON;

    INSERT INTO dbo.FHIR_Raw_Staging
    (
        ResourceName,
        ResourceId,
        RawJSON,
        ExtractionTimestamp,
        ApiUrlOrParams,
        SourceFile,
        RunId
    )
    SELECT
        B.ResourceName,
        JSON_VALUE(E.EntryJSON, '$.resource.id'),
        JSON_QUERY(E.EntryJSON, '$.resource'),
        B.ExtractionTimestamp,
        B.ApiUrlOrParams,
        B.SourceFile,
        @RunId
    FROM dbo.FHIR_Bundle_Staging B
    CROSS APPLY OPENJSON(B.RawBundleJSON, '$.entry')
        WITH
        (
            EntryJSON NVARCHAR(MAX) '$' AS JSON
        ) E
    WHERE B.ResourceName = @ResourceName
      AND B.RunId = @RunId
      AND B.ExtractionTimestamp <= @ExtractionCutoff
      AND JSON_VALUE(E.EntryJSON, '$.resource.resourceType')
          = @ResourceName;
END;
GO


------------------------------------------------------------
-- 3. UPDATE FHIR EXTRACTION WATERMARK
------------------------------------------------------------

CREATE OR ALTER PROCEDURE dbo.usp_Update_FHIR_Watermark
(
    @LastUpdated DATETIME2,
    @ResourceName VARCHAR(50),
    @RunId VARCHAR(100)
)
AS
BEGIN
    SET NOCOUNT ON;

    UPDATE dbo.FHIR_Watermark
    SET
        LastUpdated = @LastUpdated,
        LastRunId = @RunId,
        UpdatedAt = SYSUTCDATETIME()
    WHERE ResourceName = @ResourceName;

    IF @@ROWCOUNT = 0
    BEGIN
        INSERT INTO dbo.FHIR_Watermark
        (
            ResourceName,
            LastUpdated,
            LastRunId
        )
        VALUES
        (
            @ResourceName,
            @LastUpdated,
            @RunId
        );
    END;
END;
GO


------------------------------------------------------------
-- 4. TRANSFORM FHIR RESOURCES INTO CLEANED TABLES
--    Patient      : SCD Type 2
--    Other tables : Incremental upsert
------------------------------------------------------------

CREATE OR ALTER PROCEDURE cleaned.usp_Load_FHIR_Resource
(
    @ResourceName VARCHAR(50),
    @RunId VARCHAR(100)
)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    /* =====================================================
       4.1 VALIDATE PARAMETERS
       ===================================================== */

    IF @ResourceName NOT IN
       ('Patient', 'Encounter', 'Observation', 'Condition')
    BEGIN
        ;THROW 50001, 'Invalid FHIR ResourceName.', 1;
    END;

    IF @RunId IS NULL OR LTRIM(RTRIM(@RunId)) = ''
    BEGIN
        ;THROW 50002, 'RunId cannot be empty.', 1;
    END;

    IF NOT EXISTS
    (
        SELECT 1
        FROM dbo.FHIR_Raw_Staging
        WHERE ResourceName = @ResourceName
          AND RunId = @RunId
    )
    BEGIN
        ;THROW 50003, 'No staging records found for this resource and RunId.', 1;
    END;


    /* =====================================================
       4.2 PATIENT - SCD TYPE 2
       ===================================================== */

    IF @ResourceName = 'Patient'
    BEGIN
        DROP TABLE IF EXISTS #PatientSource;

        ;WITH Parsed AS
        (
            SELECT
                JSON_VALUE(RawJSON, '$.id') AS PatientId,
                JSON_VALUE(RawJSON, '$.name[0].given[0]') AS GivenName,
                JSON_VALUE(RawJSON, '$.name[0].family') AS FamilyName,
                JSON_VALUE(RawJSON, '$.gender') AS Gender,

                TRY_CONVERT(
                    DATE,
                    JSON_VALUE(RawJSON, '$.birthDate')
                ) AS BirthDate,

                JSON_VALUE(RawJSON, '$.meta.versionId') AS FHIRVersionId,

                COALESCE(
                    TRY_CONVERT(
                        DATETIMEOFFSET,
                        JSON_VALUE(RawJSON, '$.meta.lastUpdated')
                    ),
                    TODATETIMEOFFSET(ExtractionTimestamp, '+00:00')
                ) AS SourceLastUpdated,

                StagingId

            FROM dbo.FHIR_Raw_Staging
            WHERE ResourceName = @ResourceName
              AND RunId = @RunId
              AND ISJSON(RawJSON) = 1
        ),
        Ranked AS
        (
            SELECT *,
                ROW_NUMBER() OVER
                (
                    PARTITION BY PatientId
                    ORDER BY SourceLastUpdated DESC, StagingId DESC
                ) AS rn
            FROM Parsed
            WHERE PatientId IS NOT NULL
        )
        SELECT
            PatientId,
            GivenName,
            FamilyName,
            Gender,
            BirthDate,
            FHIRVersionId,
            SWITCHOFFSET(SourceLastUpdated, '+00:00') AS SourceLastUpdated,

            CONVERT(
                DATETIME2,
                SWITCHOFFSET(SourceLastUpdated, '+00:00')
            ) AS EffectiveStartDate,

            HASHBYTES(
                'SHA2_256',
                CONCAT(
                    ISNULL(GivenName, ''), '|',
                    ISNULL(FamilyName, ''), '|',
                    ISNULL(Gender, ''), '|',
                    ISNULL(CONVERT(VARCHAR(10), BirthDate, 23), '')
                )
            ) AS RowHash

        INTO #PatientSource
        FROM Ranked
        WHERE rn = 1;


        BEGIN TRANSACTION;

        -- Same attributes: update source metadata.

        UPDATE T
        SET
            T.SourceLastUpdated = S.SourceLastUpdated,
            T.FHIRVersionId = S.FHIRVersionId,
            T.UpdatedAt = SYSUTCDATETIME()
        FROM cleaned.Patient T
        INNER JOIN #PatientSource S
            ON T.PatientId = S.PatientId
        WHERE T.IsCurrent = 1
          AND T.RowHash = S.RowHash
          AND S.SourceLastUpdated >
              ISNULL(
                  T.SourceLastUpdated,
                  CONVERT(DATETIMEOFFSET, '1900-01-01T00:00:00+00:00')
              );


        -- Changed attributes: expire the previous version.

        UPDATE T
        SET
            T.EffectiveEndDate = S.EffectiveStartDate,
            T.IsCurrent = 0,
            T.UpdatedAt = SYSUTCDATETIME()
        FROM cleaned.Patient T
        INNER JOIN #PatientSource S
            ON T.PatientId = S.PatientId
        WHERE T.IsCurrent = 1
          AND ISNULL(T.RowHash, 0x) <> S.RowHash
          AND S.SourceLastUpdated >
              ISNULL(
                  T.SourceLastUpdated,
                  CONVERT(DATETIMEOFFSET, '1900-01-01T00:00:00+00:00')
              );


        -- Insert new patients and new SCD2 versions.

        INSERT INTO cleaned.Patient
        (
            PatientId,
            GivenName,
            FamilyName,
            Gender,
            BirthDate,
            FHIRVersionId,
            SourceLastUpdated,
            EffectiveStartDate,
            EffectiveEndDate,
            IsCurrent,
            RowHash
        )
        SELECT
            S.PatientId,
            S.GivenName,
            S.FamilyName,
            S.Gender,
            S.BirthDate,
            S.FHIRVersionId,
            S.SourceLastUpdated,
            S.EffectiveStartDate,
            NULL,
            1,
            S.RowHash
        FROM #PatientSource S
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM cleaned.Patient T
            WHERE T.PatientId = S.PatientId
              AND T.IsCurrent = 1
        );

        COMMIT TRANSACTION;

        PRINT 'Patient transformation completed successfully.';
    END


    /* =====================================================
       4.3 ENCOUNTER - INCREMENTAL UPSERT
       ===================================================== */

    ELSE IF @ResourceName = 'Encounter'
    BEGIN
        DROP TABLE IF EXISTS #EncounterSource;

        ;WITH Parsed AS
        (
            SELECT
                JSON_VALUE(RawJSON, '$.id') AS EncounterId,

                CASE
                    WHEN CHARINDEX('Patient/', R.PatientReference) > 0
                    THEN SUBSTRING(
                        R.PatientReference,
                        CHARINDEX('Patient/', R.PatientReference) + 8,
                        CHARINDEX(
                            '/',
                            R.PatientReference + '/',
                            CHARINDEX('Patient/', R.PatientReference) + 8
                        ) -
                        (CHARINDEX('Patient/', R.PatientReference) + 8)
                    )
                END AS PatientId,

                JSON_VALUE(RawJSON, '$.status') AS Status,
                JSON_VALUE(RawJSON, '$.class.code') AS ClassCode,

                TRY_CONVERT(
                    DATETIME2,
                    JSON_VALUE(RawJSON, '$.period.start')
                ) AS StartDate,

                TRY_CONVERT(
                    DATETIME2,
                    JSON_VALUE(RawJSON, '$.period.end')
                ) AS EndDate,

                COALESCE(
                    TRY_CONVERT(
                        DATETIMEOFFSET,
                        JSON_VALUE(RawJSON, '$.meta.lastUpdated')
                    ),
                    TODATETIMEOFFSET(ExtractionTimestamp, '+00:00')
                ) AS SourceLastUpdated,

                StagingId

            FROM dbo.FHIR_Raw_Staging
            CROSS APPLY
            (
                SELECT JSON_VALUE(
                    RawJSON,
                    '$.subject.reference'
                ) AS PatientReference
            ) R
            WHERE ResourceName = @ResourceName
              AND RunId = @RunId
              AND ISJSON(RawJSON) = 1
        ),
        Ranked AS
        (
            SELECT *,
                ROW_NUMBER() OVER
                (
                    PARTITION BY EncounterId
                    ORDER BY SourceLastUpdated DESC, StagingId DESC
                ) AS rn
            FROM Parsed
            WHERE EncounterId IS NOT NULL
        )
        SELECT
            EncounterId,
            PatientId,
            Status,
            ClassCode,
            StartDate,
            EndDate,
            SourceLastUpdated
        INTO #EncounterSource
        FROM Ranked
        WHERE rn = 1;


        BEGIN TRANSACTION;

        UPDATE T
        SET
            T.PatientId = S.PatientId,
            T.Status = S.Status,
            T.ClassCode = S.ClassCode,
            T.StartDate = S.StartDate,
            T.EndDate = S.EndDate,
            T.SourceLastUpdated = S.SourceLastUpdated,
            T.UpdatedAt = SYSUTCDATETIME()
        FROM cleaned.Encounter T
        INNER JOIN #EncounterSource S
            ON T.EncounterId = S.EncounterId
        WHERE S.SourceLastUpdated >
              ISNULL(
                  T.SourceLastUpdated,
                  CONVERT(DATETIMEOFFSET, '1900-01-01T00:00:00+00:00')
              );


        INSERT INTO cleaned.Encounter
        (
            EncounterId,
            PatientId,
            Status,
            ClassCode,
            StartDate,
            EndDate,
            SourceLastUpdated
        )
        SELECT
            S.EncounterId,
            S.PatientId,
            S.Status,
            S.ClassCode,
            S.StartDate,
            S.EndDate,
            S.SourceLastUpdated
        FROM #EncounterSource S
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM cleaned.Encounter T
            WHERE T.EncounterId = S.EncounterId
        );

        COMMIT TRANSACTION;

        PRINT 'Encounter transformation completed successfully.';
    END


    /* =====================================================
       4.4 OBSERVATION - INCREMENTAL UPSERT
       ===================================================== */

    ELSE IF @ResourceName = 'Observation'
    BEGIN
        DROP TABLE IF EXISTS #ObservationSource;

        ;WITH Parsed AS
        (
            SELECT
                JSON_VALUE(RawJSON, '$.id') AS ObservationId,

                CASE
                    WHEN CHARINDEX('Patient/', R.PatientReference) > 0
                    THEN SUBSTRING(
                        R.PatientReference,
                        CHARINDEX('Patient/', R.PatientReference) + 8,
                        CHARINDEX(
                            '/',
                            R.PatientReference + '/',
                            CHARINDEX('Patient/', R.PatientReference) + 8
                        ) -
                        (CHARINDEX('Patient/', R.PatientReference) + 8)
                    )
                END AS PatientId,

                JSON_VALUE(RawJSON, '$.status') AS Status,

                JSON_VALUE(
                    RawJSON,
                    '$.code.coding[0].code'
                ) AS Code,

                COALESCE(
                    JSON_VALUE(RawJSON, '$.code.text'),
                    JSON_VALUE(RawJSON, '$.code.coding[0].display')
                ) AS Description,

                TRY_CONVERT(
                    DECIMAL(18,4),
                    JSON_VALUE(RawJSON, '$.valueQuantity.value')
                ) AS ValueQuantity,

                JSON_VALUE(
                    RawJSON,
                    '$.valueQuantity.unit'
                ) AS Unit,

                COALESCE(
                    TRY_CONVERT(
                        DATETIME2,
                        JSON_VALUE(RawJSON, '$.effectiveDateTime')
                    ),
                    TRY_CONVERT(
                        DATETIME2,
                        JSON_VALUE(RawJSON, '$.effectivePeriod.start')
                    )
                ) AS EffectiveDate,

                COALESCE(
                    TRY_CONVERT(
                        DATETIMEOFFSET,
                        JSON_VALUE(RawJSON, '$.meta.lastUpdated')
                    ),
                    TODATETIMEOFFSET(ExtractionTimestamp, '+00:00')
                ) AS SourceLastUpdated,

                StagingId

            FROM dbo.FHIR_Raw_Staging
            CROSS APPLY
            (
                SELECT JSON_VALUE(
                    RawJSON,
                    '$.subject.reference'
                ) AS PatientReference
            ) R
            WHERE ResourceName = @ResourceName
              AND RunId = @RunId
              AND ISJSON(RawJSON) = 1
        ),
        Ranked AS
        (
            SELECT *,
                ROW_NUMBER() OVER
                (
                    PARTITION BY ObservationId
                    ORDER BY SourceLastUpdated DESC, StagingId DESC
                ) AS rn
            FROM Parsed
            WHERE ObservationId IS NOT NULL
        )
        SELECT
            ObservationId,
            PatientId,
            Status,
            Code,
            Description,
            ValueQuantity,
            Unit,
            EffectiveDate,
            SourceLastUpdated
        INTO #ObservationSource
        FROM Ranked
        WHERE rn = 1;


        BEGIN TRANSACTION;

        UPDATE T
        SET
            T.PatientId = S.PatientId,
            T.Status = S.Status,
            T.Code = S.Code,
            T.Description = S.Description,
            T.ValueQuantity = S.ValueQuantity,
            T.Unit = S.Unit,
            T.EffectiveDate = S.EffectiveDate,
            T.SourceLastUpdated = S.SourceLastUpdated,
            T.UpdatedAt = SYSUTCDATETIME()
        FROM cleaned.Observation T
        INNER JOIN #ObservationSource S
            ON T.ObservationId = S.ObservationId
        WHERE S.SourceLastUpdated >
              ISNULL(
                  T.SourceLastUpdated,
                  CONVERT(DATETIMEOFFSET, '1900-01-01T00:00:00+00:00')
              );


        INSERT INTO cleaned.Observation
        (
            ObservationId,
            PatientId,
            Status,
            Code,
            Description,
            ValueQuantity,
            Unit,
            EffectiveDate,
            SourceLastUpdated
        )
        SELECT
            S.ObservationId,
            S.PatientId,
            S.Status,
            S.Code,
            S.Description,
            S.ValueQuantity,
            S.Unit,
            S.EffectiveDate,
            S.SourceLastUpdated
        FROM #ObservationSource S
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM cleaned.Observation T
            WHERE T.ObservationId = S.ObservationId
        );

        COMMIT TRANSACTION;

        PRINT 'Observation transformation completed successfully.';
    END


    /* =====================================================
       4.5 CONDITION - INCREMENTAL UPSERT
       ===================================================== */

    ELSE IF @ResourceName = 'Condition'
    BEGIN
        DROP TABLE IF EXISTS #ConditionSource;

        ;WITH Parsed AS
        (
            SELECT
                JSON_VALUE(RawJSON, '$.id') AS ConditionId,

                CASE
                    WHEN CHARINDEX('Patient/', R.PatientReference) > 0
                    THEN SUBSTRING(
                        R.PatientReference,
                        CHARINDEX('Patient/', R.PatientReference) + 8,
                        CHARINDEX(
                            '/',
                            R.PatientReference + '/',
                            CHARINDEX('Patient/', R.PatientReference) + 8
                        ) -
                        (CHARINDEX('Patient/', R.PatientReference) + 8)
                    )
                END AS PatientId,

                JSON_VALUE(
                    RawJSON,
                    '$.clinicalStatus.coding[0].code'
                ) AS ClinicalStatus,

                JSON_VALUE(
                    RawJSON,
                    '$.verificationStatus.coding[0].code'
                ) AS VerificationStatus,

                JSON_VALUE(
                    RawJSON,
                    '$.code.coding[0].code'
                ) AS Code,

                COALESCE(
                    JSON_VALUE(RawJSON, '$.code.text'),
                    JSON_VALUE(RawJSON, '$.code.coding[0].display')
                ) AS Description,

                COALESCE(
                    TRY_CONVERT(
                        DATETIME2,
                        JSON_VALUE(RawJSON, '$.onsetDateTime')
                    ),
                    TRY_CONVERT(
                        DATETIME2,
                        JSON_VALUE(RawJSON, '$.onsetPeriod.start')
                    )
                ) AS OnsetDate,

                TRY_CONVERT(
                    DATETIME2,
                    JSON_VALUE(RawJSON, '$.recordedDate')
                ) AS RecordedDate,

                COALESCE(
                    TRY_CONVERT(
                        DATETIMEOFFSET,
                        JSON_VALUE(RawJSON, '$.meta.lastUpdated')
                    ),
                    TODATETIMEOFFSET(ExtractionTimestamp, '+00:00')
                ) AS SourceLastUpdated,

                StagingId

            FROM dbo.FHIR_Raw_Staging
            CROSS APPLY
            (
                SELECT JSON_VALUE(
                    RawJSON,
                    '$.subject.reference'
                ) AS PatientReference
            ) R
            WHERE ResourceName = @ResourceName
              AND RunId = @RunId
              AND ISJSON(RawJSON) = 1
        ),
        Ranked AS
        (
            SELECT *,
                ROW_NUMBER() OVER
                (
                    PARTITION BY ConditionId
                    ORDER BY SourceLastUpdated DESC, StagingId DESC
                ) AS rn
            FROM Parsed
            WHERE ConditionId IS NOT NULL
        )
        SELECT
            ConditionId,
            PatientId,
            ClinicalStatus,
            VerificationStatus,
            Code,
            Description,
            OnsetDate,
            RecordedDate,
            SourceLastUpdated
        INTO #ConditionSource
        FROM Ranked
        WHERE rn = 1;


        BEGIN TRANSACTION;

        UPDATE T
        SET
            T.PatientId = S.PatientId,
            T.ClinicalStatus = S.ClinicalStatus,
            T.VerificationStatus = S.VerificationStatus,
            T.Code = S.Code,
            T.Description = S.Description,
            T.OnsetDate = S.OnsetDate,
            T.RecordedDate = S.RecordedDate,
            T.SourceLastUpdated = S.SourceLastUpdated,
            T.UpdatedAt = SYSUTCDATETIME()
        FROM cleaned.Condition T
        INNER JOIN #ConditionSource S
            ON T.ConditionId = S.ConditionId
        WHERE S.SourceLastUpdated >
              ISNULL(
                  T.SourceLastUpdated,
                  CONVERT(DATETIMEOFFSET, '1900-01-01T00:00:00+00:00')
              );


        INSERT INTO cleaned.Condition
        (
            ConditionId,
            PatientId,
            ClinicalStatus,
            VerificationStatus,
            Code,
            Description,
            OnsetDate,
            RecordedDate,
            SourceLastUpdated
        )
        SELECT
            S.ConditionId,
            S.PatientId,
            S.ClinicalStatus,
            S.VerificationStatus,
            S.Code,
            S.Description,
            S.OnsetDate,
            S.RecordedDate,
            S.SourceLastUpdated
        FROM #ConditionSource S
        WHERE NOT EXISTS
        (
            SELECT 1
            FROM cleaned.Condition T
            WHERE T.ConditionId = S.ConditionId
        );

        COMMIT TRANSACTION;

        PRINT 'Condition transformation completed successfully.';
    END;
END;
GO
