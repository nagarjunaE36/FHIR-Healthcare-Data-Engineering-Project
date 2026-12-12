
/*
============================================================
Project  : FHIR_Synapx
File     : 01_Create_Schemas_And_Tables.sql
Purpose  : Create database schemas, staging tables,
           cleaned tables, primary keys and indexes.
Database : Azure SQL Database

Execution:
Run this script against the target Azure SQL Database.

Note:
This script creates database structure only.
It does not insert data or create stored procedures/views.
============================================================
*/

------------------------------------------------------------
-- 1. CREATE DATABASE SCHEMAS
------------------------------------------------------------

IF NOT EXISTS (
    SELECT 1
    FROM sys.schemas
    WHERE name = 'cleaned'
)
BEGIN
    EXEC('CREATE SCHEMA cleaned');
END;

IF NOT EXISTS (
    SELECT 1
    FROM sys.schemas
    WHERE name = 'reporting'
)
BEGIN
    EXEC('CREATE SCHEMA reporting');
END;


------------------------------------------------------------
-- 2. CREATE STAGING TABLES
------------------------------------------------------------

-- 2.1 FHIR Bundle Staging
-- Stores the original FHIR Bundle JSON received from API.

IF OBJECT_ID('dbo.FHIR_Bundle_Staging', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.FHIR_Bundle_Staging
    (
        StagingId BIGINT IDENTITY(1,1) NOT NULL,
        ResourceName VARCHAR(50) NOT NULL,
        RawBundleJSON NVARCHAR(MAX) NOT NULL,
        ExtractionTimestamp DATETIME2(7) NOT NULL,
        ApiUrlOrParams NVARCHAR(4000) NULL,
        SourceFile NVARCHAR(2000) NULL,
        RunId VARCHAR(100) NULL,

        CONSTRAINT PK_FHIR_Bundle_Staging
            PRIMARY KEY (StagingId)
    );
END;


-- 2.2 FHIR Raw Staging
-- Stores individual FHIR resource JSON records.

IF OBJECT_ID('dbo.FHIR_Raw_Staging', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.FHIR_Raw_Staging
    (
        StagingId BIGINT IDENTITY(1,1) NOT NULL,
        ResourceName VARCHAR(50) NOT NULL,
        ResourceId VARCHAR(100) NULL,
        RawJSON NVARCHAR(MAX) NOT NULL,
        ExtractionTimestamp DATETIME2(7) NOT NULL,
        ApiUrlOrParams NVARCHAR(4000) NULL,
        SourceFile NVARCHAR(2000) NULL,
        RunId VARCHAR(100) NOT NULL,

        CONSTRAINT PK_FHIR_Raw_Staging
            PRIMARY KEY (StagingId)
    );
END;


-- 2.3 FHIR Watermark
-- Tracks extraction progress for each FHIR resource.

IF OBJECT_ID('dbo.FHIR_Watermark', 'U') IS NULL
BEGIN
    CREATE TABLE dbo.FHIR_Watermark
    (
        ResourceName VARCHAR(50) NOT NULL,
        LastUpdated DATETIME2(7) NULL,
        LastRunId VARCHAR(100) NULL,
        UpdatedAt DATETIME2(7) NOT NULL,

        CONSTRAINT PK_FHIR_Watermark
            PRIMARY KEY (ResourceName)
    );
END;


------------------------------------------------------------
-- 3. CREATE CLEANED TABLES
------------------------------------------------------------

-- 3.1 Patient
-- Maintains patient history using SCD Type 2.

IF OBJECT_ID('cleaned.Patient', 'U') IS NULL
BEGIN
    CREATE TABLE cleaned.Patient
    (
        PatientKey BIGINT IDENTITY(1,1) NOT NULL,
        PatientId VARCHAR(100) NOT NULL,
        GivenName VARCHAR(200) NULL,
        FamilyName VARCHAR(200) NULL,
        Gender VARCHAR(20) NULL,
        BirthDate DATE NULL,
        FHIRVersionId VARCHAR(50) NULL,
        SourceLastUpdated DATETIMEOFFSET(7) NULL,
        EffectiveStartDate DATETIME2(7) NOT NULL,
        EffectiveEndDate DATETIME2(7) NULL,
        IsCurrent BIT NOT NULL,
        RowHash VARBINARY(32) NULL,
        CreatedAt DATETIME2(7) NOT NULL,
        UpdatedAt DATETIME2(7) NULL,

        CONSTRAINT PK_cleaned_Patient
            PRIMARY KEY (PatientKey)
    );
END;


-- 3.2 Encounter
-- Stores cleaned patient encounter information.

IF OBJECT_ID('cleaned.Encounter', 'U') IS NULL
BEGIN
    CREATE TABLE cleaned.Encounter
    (
        EncounterId VARCHAR(100) NOT NULL,
        PatientId VARCHAR(100) NULL,
        Status VARCHAR(50) NULL,
        ClassCode VARCHAR(50) NULL,
        StartDate DATETIME2(7) NULL,
        EndDate DATETIME2(7) NULL,
        CreatedAt DATETIME2(7) NOT NULL,
        UpdatedAt DATETIME2(7) NULL,
        SourceLastUpdated DATETIMEOFFSET(7) NULL,

        CONSTRAINT PK_cleaned_Encounter
            PRIMARY KEY (EncounterId)
    );
END;


-- 3.3 Observation
-- Stores cleaned clinical observation information.

IF OBJECT_ID('cleaned.Observation', 'U') IS NULL
BEGIN
    CREATE TABLE cleaned.Observation
    (
        ObservationId VARCHAR(100) NOT NULL,
        PatientId VARCHAR(100) NULL,
        Status VARCHAR(50) NULL,
        Code VARCHAR(100) NULL,
        Description VARCHAR(500) NULL,
        ValueQuantity DECIMAL(18,4) NULL,
        Unit VARCHAR(50) NULL,
        EffectiveDate DATETIME2(7) NULL,
        CreatedAt DATETIME2(7) NOT NULL,
        UpdatedAt DATETIME2(7) NULL,
        SourceLastUpdated DATETIMEOFFSET(7) NULL,

        CONSTRAINT PK_cleaned_Observation
            PRIMARY KEY (ObservationId)
    );
END;


-- 3.4 Condition
-- Stores cleaned patient condition information.

IF OBJECT_ID('cleaned.Condition', 'U') IS NULL
BEGIN
    CREATE TABLE cleaned.Condition
    (
        ConditionId VARCHAR(100) NOT NULL,
        PatientId VARCHAR(100) NULL,
        ClinicalStatus VARCHAR(50) NULL,
        VerificationStatus VARCHAR(50) NULL,
        Code VARCHAR(100) NULL,
        Description VARCHAR(500) NULL,
        OnsetDate DATETIME2(7) NULL,
        RecordedDate DATETIME2(7) NULL,
        CreatedAt DATETIME2(7) NOT NULL,
        UpdatedAt DATETIME2(7) NULL,
        SourceLastUpdated DATETIMEOFFSET(7) NULL,

        CONSTRAINT PK_cleaned_Condition
            PRIMARY KEY (ConditionId)
    );
END;


------------------------------------------------------------
-- 4. CREATE INDEXES
------------------------------------------------------------

-- Only one current version of a PatientId is allowed.
-- Historical Patient versions remain in the table.

IF NOT EXISTS
(
    SELECT 1
    FROM sys.indexes
    WHERE name = 'UX_cleaned_Patient_Current'
      AND object_id = OBJECT_ID('cleaned.Patient')
)
BEGIN
    CREATE UNIQUE NONCLUSTERED INDEX UX_cleaned_Patient_Current
    ON cleaned.Patient (PatientId)
    WHERE IsCurrent = 1;
END;


------------------------------------------------------------
-- 5. VALIDATION SUMMARY
------------------------------------------------------------

-- Lists all tables created in this project.

SELECT
    SCHEMA_NAME(t.schema_id) AS SchemaName,
    t.name AS TableName,
    COUNT(c.column_id) AS TotalColumns
FROM sys.tables t
INNER JOIN sys.columns c
    ON t.object_id = c.object_id
WHERE
    (SCHEMA_NAME(t.schema_id) = 'dbo'
     AND t.name IN (
        'FHIR_Bundle_Staging',
        'FHIR_Raw_Staging',
        'FHIR_Watermark'
     ))
    OR
    (SCHEMA_NAME(t.schema_id) = 'cleaned'
     AND t.name IN (
        'Patient',
        'Encounter',
        'Observation',
        'Condition'
     ))
GROUP BY
    t.schema_id,
    t.name
ORDER BY
    SchemaName,
    TableName;

-- Verify the Patient SCD Type 2 unique index.

SELECT
    name AS IndexName,
    is_unique AS IsUnique,
    filter_definition AS FilterDefinition
FROM sys.indexes
WHERE object_id = OBJECT_ID('cleaned.Patient')
  AND name = 'UX_cleaned_Patient_Current';
