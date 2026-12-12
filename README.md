# FHIR Healthcare Data Engineering Project

## 1. Project Overview

This project implements an end-to-end healthcare data engineering solution using the HL7 FHIR R4 standard.

The solution extracts healthcare resources from the public HAPI FHIR R4 REST API, stores raw JSON responses in Azure Data Lake Storage Gen2, processes the data using Azure SQL Database, and provides structured reporting views for downstream analytics.

### Objectives

- Integrate with a REST API to extract FHIR resources.
- Implement parameterized ingestion using Azure Data Factory.
- Store raw JSON data in the ADLS Gen2 Bronze layer.
- Load and process FHIR Bundle responses in SQL staging tables.
- Transform raw JSON into structured relational tables.
- Implement incremental extraction using the FHIR `_lastUpdated` parameter.
- Implement SCD Type 2 for Patient historical tracking.
- Create SQL reporting views for healthcare analytics.

## 2. Source System

| Property | Details |
|---|---|
| Source System | HAPI FHIR |
| FHIR Version | R4 |
| API Type | REST API |
| Base URL | `https://hapi.fhir.org/baseR4` |

### FHIR Resources

| Resource | Description |
|---|---|
| Patient | Patient demographics and identification |
| Encounter | Patient healthcare encounters |
| Observation | Clinical observations and measurements |
| Condition | Patient clinical conditions |

The solution uses the public HAPI FHIR test server. Its data may include synthetic records and inconsistencies.

## 3. Technology Stack

| Technology | Purpose |
|---|---|
| Azure Data Factory | Data ingestion and orchestration |
| Azure Data Lake Storage Gen2 | Raw JSON storage |
| Azure SQL Database | Staging, transformation and reporting |
| REST API | Source data extraction |
| T-SQL | JSON parsing and data transformation |
| Visual Studio Code | Documentation and project organization |

## 4. Solution Architecture

The project follows a layered data processing architecture.

```text
             HAPI FHIR R4 REST API
                       |
                       v
              Azure Data Factory
                       |
                       v
                Bronze Layer
                (ADLS Gen2)
                       |
                       v
             FHIR Bundle Staging
                 (SQL DB)
                       |
                       v
               FHIR Raw Staging
                 (SQL DB)
                       |
                       v
                 Cleaned Layer
                 (SQL DB)
                       |
                       v
                Reporting Layer
                 (SQL Views)
                       |
                       v
             Analytics / Reporting
```

### Data Layers

**Bronze Layer – ADLS Gen2**

- Stores original FHIR Bundle JSON responses.
- Organizes data by resource, extraction date and ingestion pipeline Run ID.
- Preserves raw source data for downstream processing.

Example folder structure:

```text
bronze/
├── Patient/
├── Encounter/
├── Observation/
└── Condition/
```

**SQL Staging Layer**

- Stores raw FHIR Bundle JSON and extraction metadata.
- Extracts individual resources from FHIR Bundle entries.
- Captures resource name, resource ID, extraction timestamp, source file and Run ID.

**Cleaned Layer**

- Parses FHIR JSON into structured SQL columns.
- Applies data cleansing and deduplication.
- Implements Patient SCD Type 2.
- Uses incremental upsert logic for other resource types.

**Reporting Layer**

Provides SQL views for patient demographics, encounters per patient, observation trends and condition summaries.

## 5. Azure Data Factory Implementation

The solution contains three pipelines.

| Pipeline | Responsibility |
|---|---|
| `PL_Master_FHIR` | Orchestrates ingestion and transformation. |
| `PL_Ingest_FHIR_Resources` | Extracts API data and loads Bronze and SQL staging layers. |
| `PL_Transform_FHIR` | Executes SQL transformations and populates cleaned tables. |

### Master Pipeline

The master pipeline executes the ingestion pipeline first and invokes the transformation pipeline only after successful ingestion.

The ingestion pipeline Run ID is passed to the transformation pipeline through:

```text
@activity('ExecuteIngestionPipeline').output.pipelineRunId
```

### Ingestion Pipeline

The ingestion pipeline processes Patient, Encounter, Observation and Condition sequentially.

Main activities:

1. `Set_Extraction_Cutoff`
2. `ForEach_FHIR_Resources`
3. `Lookup_FHIR_Watermark`
4. `Copy_FHIR_To_Bronze`
5. `Lookup_Bronze_FHIR_Bundle`
6. `Insert_FHIR_Bundle_SQL`
7. `Load_FHIR_SQL_Staging`
8. `Update_FHIR_Watermark`

The REST Copy activity is configured with a pagination rule to follow the FHIR Bundle's next-page URL.

### Transformation Pipeline

The transformation pipeline uses one generic stored procedure:

`cleaned.usp_Load_FHIR_Resource`

It accepts the resource name and ingestion Run ID and processes the corresponding records from SQL raw staging.

## 6. SQL Database Implementation

### Staging Tables

| Table | Description |
|---|---|
| `dbo.FHIR_Bundle_Staging` | Stores raw FHIR Bundle JSON and extraction metadata. |
| `dbo.FHIR_Raw_Staging` | Stores individual FHIR resource JSON records. |
| `dbo.FHIR_Watermark` | Maintains resource-level extraction watermark information. |

### Cleaned Tables

| Table | Description |
|---|---|
| `cleaned.Patient` | Patient demographics and historical versions. |
| `cleaned.Encounter` | Structured encounter information. |
| `cleaned.Observation` | Structured clinical observations. |
| `cleaned.Condition` | Structured clinical conditions. |

### Stored Procedures

| Procedure | Description |
|---|---|
| `dbo.usp_Insert_FHIR_Bundle` | Validates and inserts FHIR Bundle JSON into staging. |
| `dbo.usp_Load_FHIR_Staging` | Extracts individual resources from the stored Bundle. |
| `dbo.usp_Update_FHIR_Watermark` | Updates the resource watermark. |
| `cleaned.usp_Load_FHIR_Resource` | Performs resource-specific transformations and loads cleaned tables. |

### Reporting Views

| View | Description |
|---|---|
| `reporting.vw_PatientDemographics` | Displays current patient demographic information. |
| `reporting.vw_EncountersPerPatient` | Summarizes encounters by patient. |
| `reporting.vw_ObservationTrends` | Provides structured observation information. |
| `reporting.vw_ConditionSummary` | Provides condition information for reporting. |

## 7. Incremental Loading, Pagination and SCD Type 2

### Incremental Loading

- Implemented incremental extraction using the FHIR `_lastUpdated` search parameter.
- Maintains resource-level watermarks in `dbo.FHIR_Watermark`.
- Uses the previous watermark and extraction cutoff to define the extraction window.
- Supports parameterized extraction for all four FHIR resources.

### Pagination

- Configured REST API pagination using the FHIR Bundle `next` link.
- Uses the `AbsoluteUrl` pagination rule to navigate subsequent API pages.
- Configured API page size using `_count=50`.

### Patient SCD Type 2

Patient historical changes are maintained using SCD Type 2.

When tracked patient attributes change:

- The existing current record is expired.
- `IsCurrent` is changed to `0`.
- The effective end date is populated.
- A new version is inserted with `IsCurrent = 1`.

This preserves historical patient information while maintaining one current version per Patient ID.

## 8. Deployment and Execution Instructions

### Prerequisites

- Azure subscription.
- Azure Data Factory instance.
- ADLS Gen2 storage account.
- Azure SQL Database.
- Access to the public HAPI FHIR R4 API.

### Deployment Steps

1. Import the ADF ARM template or pipeline JSON definitions into the target Data Factory.
2. Configure the REST linked service for the HAPI FHIR API.
3. Configure the ADLS Gen2 linked service and datasets.
4. Configure the Azure SQL Database linked service.
5. Execute SQL DDL scripts to create schemas and tables.
6. Execute stored procedure scripts.
7. Execute reporting view scripts.
8. Validate linked services and dataset configurations.
9. Execute `PL_Master_FHIR`.
10. Verify Bronze files, SQL staging records, cleaned tables and reporting views.

### Parameters and Configuration

| Parameter | Description |
|---|---|
| `p_resource_list` | Array containing the FHIR resources to process. |
| `p_run_id` | Ingestion pipeline Run ID passed to the transformation pipeline. |
| `p_resource_name` | Resource currently being processed. |
| `p_last_updated` | Previous resource watermark. |
| `p_extraction_cutoff` | Upper boundary of the extraction window. |
| `_count=50` | Requested API page size. |

Environment-specific connection settings must be configured during deployment. Credentials and secrets are excluded from this submission.

## 9. Execution Evidence

The following successful execution was verified in Azure Data Factory Monitor.

| Property | Value |
|---|---|
| Data Factory | `adf-synapx-fhir-dev` |
| Master Pipeline | `PL_Master_FHIR` |
| Master Run ID | `fb068087-03e6-4c12-b689-2a70a32eb893` |
| Ingestion Run ID | `f3d16d5e-eadb-4584-9bd8-de0605954b16` |
| Transformation Run ID | `5d45e3e4-11a5-4ac2-acdf-e48ecddcd452` |
| Overall Status | Succeeded |

### Latest Ingestion Summary

| Resource | Records |
|---|---:|
| Patient | 20 |
| Encounter | 11 |
| Observation | 9 |
| Condition | 7 |
| **Total** | **47** |

### Reporting View Validation

| Reporting View | Records |
|---|---:|
| `vw_PatientDemographics` | 88 |
| `vw_EncountersPerPatient` | 88 |
| `vw_ObservationTrends` | 59 |
| `vw_ConditionSummary` | 57 |

These reporting counts reflect the database state at the time of validation, not necessarily the number of records ingested in the latest run.

## 10. Data Quality and Known Data Characteristics

The following data quality checks were performed:

- Duplicate business-key validation.
- Null resource ID validation.
- Patient SCD Type 2 integrity validation.
- Source JSON and cleaned data comparison.
- Date and value screening.
- Patient reference integrity checks.

### Known Data Characteristics

1. Some Encounter, Observation and Condition records reference Patient IDs that are not available in the ingested Patient dataset.
2. Two Encounter records contain unusual future timestamps originating from synthetic source data.
3. Some component-based Observation values are not fully represented by the current `valueQuantity` transformation.
4. The public HAPI FHIR server contains synthetic and potentially inconsistent test data.

These characteristics are retained as source-data and transformation limitations.

## 11. Security Considerations

- No credentials, passwords, access keys or secrets are included in the submission.
- Linked-service authentication must be configured securely in the target environment.
- No real or sensitive patient information is intentionally included in the submission.
- The source is a public FHIR test server.

## 12. Submission Contents

The project archive contains the following deliverables:

1. Azure Data Factory ARM template or pipeline and supporting JSON definitions.
2. SQL DDL scripts for staging and cleaned tables.
3. SQL stored procedures.
4. SQL reporting view definitions.
5. This README document.
6. A short screen recording demonstrating pipeline execution and resulting SQL tables and views.

---

**Project:** FHIR Healthcare Data Engineering  
**FHIR Standard:** HL7 FHIR R4  
**Cloud Platform:** Microsoft Azure