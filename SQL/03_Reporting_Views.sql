
/* ============================================================
   Project : FHIR_Synapx
   File    : 03_Reporting_Views.sql
   Purpose : Create or update reporting views
   ============================================================ */

-- 1. Patient Demographics View
CREATE OR ALTER VIEW reporting.vw_PatientDemographics
AS
SELECT
    PatientId,
    GivenName,
    FamilyName,
    CONCAT(
        ISNULL(GivenName, ''),
        ' ',
        ISNULL(FamilyName, '')
    ) AS FullName,
    Gender,
    BirthDate,
    SourceLastUpdated,
    EffectiveStartDate
FROM cleaned.Patient
WHERE IsCurrent = 1;
GO


-- 2. Encounters Per Patient View
CREATE OR ALTER VIEW reporting.vw_EncountersPerPatient
AS
SELECT
    p.PatientId,
    p.GivenName,
    p.FamilyName,
    p.Gender,
    COUNT(e.EncounterId) AS TotalEncounters,
    MIN(e.StartDate) AS FirstEncounterDate,
    MAX(e.StartDate) AS LatestEncounterDate
FROM cleaned.Patient p
LEFT JOIN cleaned.Encounter e
    ON p.PatientId = e.PatientId
WHERE p.IsCurrent = 1
GROUP BY
    p.PatientId,
    p.GivenName,
    p.FamilyName,
    p.Gender;
GO


-- 3. Observation Trends View
CREATE OR ALTER VIEW reporting.vw_ObservationTrends
AS
SELECT
    o.ObservationId,
    o.PatientId,
    p.GivenName,
    p.FamilyName,
    o.Code,
    o.Description,
    o.ValueQuantity,
    o.Unit,
    o.EffectiveDate,
    o.Status
FROM cleaned.Observation o
LEFT JOIN cleaned.Patient p
    ON o.PatientId = p.PatientId
    AND p.IsCurrent = 1;
GO


-- 4. Condition Summary View
CREATE OR ALTER VIEW reporting.vw_ConditionSummary
AS
SELECT
    c.ConditionId,
    c.PatientId,
    p.GivenName,
    p.FamilyName,
    c.ClinicalStatus,
    c.VerificationStatus,
    c.Code,
    c.Description,
    c.OnsetDate,
    c.RecordedDate
FROM cleaned.Condition c
LEFT JOIN cleaned.Patient p
    ON c.PatientId = p.PatientId
    AND p.IsCurrent = 1;
GO
