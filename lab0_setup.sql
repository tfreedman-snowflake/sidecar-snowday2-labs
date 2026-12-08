-- =====================================================================
-- Sidecar Snowday 2 - LAB 0: SETUP (run once, before Lab 1 and Lab 2)
--
-- Creates every role, warehouse, database and grant the two labs need,
-- then checks they're in place. Safe to re-run (IF NOT EXISTS everywhere).
--
-- Run as:  ACCOUNTADMIN  (or SECURITYADMIN + SYSADMIN for the parts noted)
-- Needs:   Enterprise edition or higher (row access + masking in Lab 2)
--
-- What it creates
--   SD2_LAB_ROLE        builder role for both labs; owns SIDECAR_SNOWDAY2
--   SD2_CONTACT_CENTER  Lab 2 consumer: contact center reps (all members, names visible)
--   SD2_EMPLOYER_ACME   Lab 2 consumer: one employer's HR analyst (Acme only, names masked)
--   SD2_LAB_WH          XS warehouse, auto-suspend 60s
--   SIDECAR_SNOWDAY2    database with schemas LAB, MEMBER360, AGENTS, GOVERNANCE
--
-- Teardown is at the bottom.
-- =====================================================================

USE ROLE ACCOUNTADMIN;
SET me = CURRENT_USER();

-- ---------------------------------------------------------------------
-- 1. Roles (USERADMIN / SECURITYADMIN can do this part)
--    All roll up to SYSADMIN. The consumer roles are NOT granted to the
--    lab role, otherwise the lab role would inherit the employer filter.
-- ---------------------------------------------------------------------
CREATE ROLE IF NOT EXISTS SD2_LAB_ROLE       COMMENT = 'Snowday 2 labs: builder role';
CREATE ROLE IF NOT EXISTS SD2_CONTACT_CENTER COMMENT = 'Snowday 2 Lab 2: contact center reps';
CREATE ROLE IF NOT EXISTS SD2_EMPLOYER_ACME  COMMENT = 'Snowday 2 Lab 2: Acme Logistics HR analyst';

GRANT ROLE SD2_LAB_ROLE       TO ROLE SYSADMIN;
GRANT ROLE SD2_CONTACT_CENTER TO ROLE SYSADMIN;
GRANT ROLE SD2_EMPLOYER_ACME  TO ROLE SYSADMIN;

-- You need all three to run the labs and switch roles in Lab 2 Part D
GRANT ROLE SD2_LAB_ROLE       TO USER IDENTIFIER($me);
GRANT ROLE SD2_CONTACT_CENTER TO USER IDENTIFIER($me);
GRANT ROLE SD2_EMPLOYER_ACME  TO USER IDENTIFIER($me);

-- ---------------------------------------------------------------------
-- 2. Warehouse (SYSADMIN can do this part)
-- ---------------------------------------------------------------------
CREATE WAREHOUSE IF NOT EXISTS SD2_LAB_WH
  WAREHOUSE_SIZE = XSMALL AUTO_SUSPEND = 60 AUTO_RESUME = TRUE INITIALLY_SUSPENDED = TRUE
  COMMENT = 'Snowday 2 labs';
GRANT USAGE ON WAREHOUSE SD2_LAB_WH TO ROLE SD2_LAB_ROLE;
GRANT USAGE ON WAREHOUSE SD2_LAB_WH TO ROLE SD2_CONTACT_CENTER;
GRANT USAGE ON WAREHOUSE SD2_LAB_WH TO ROLE SD2_EMPLOYER_ACME;

-- ---------------------------------------------------------------------
-- 3. Database + schemas, owned by the lab role
--    Owning the database lets SD2_LAB_ROLE create everything the labs need
--    inside it: tables, views, ML models, semantic views, Cortex Search,
--    agents, row access and masking policies.
-- ---------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS SIDECAR_SNOWDAY2 COMMENT = 'Snowday 2 labs (synthetic data)';
GRANT OWNERSHIP ON DATABASE SIDECAR_SNOWDAY2 TO ROLE SD2_LAB_ROLE COPY CURRENT GRANTS;

USE ROLE SD2_LAB_ROLE;
CREATE SCHEMA IF NOT EXISTS SIDECAR_SNOWDAY2.LAB;          -- Lab 1
CREATE SCHEMA IF NOT EXISTS SIDECAR_SNOWDAY2.MEMBER360;    -- Lab 2 data, semantic view, search
CREATE SCHEMA IF NOT EXISTS SIDECAR_SNOWDAY2.AGENTS;       -- Lab 2 agent
CREATE SCHEMA IF NOT EXISTS SIDECAR_SNOWDAY2.GOVERNANCE;   -- Lab 2 policies + mapping table
USE ROLE ACCOUNTADMIN;

-- ---------------------------------------------------------------------
-- 4. Cortex access
--    Builder role: CORTEX_USER   (AI functions + Cortex Search + agents)
--    Consumer roles: CORTEX_AGENT_USER (agents / CoWork only, no AI functions)
--    If you revoked CORTEX_USER from PUBLIC after Snowday 1, these are the
--    targeted grants that replace it.
-- ---------------------------------------------------------------------
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER       TO ROLE SD2_LAB_ROLE;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_AGENT_USER TO ROLE SD2_CONTACT_CENTER;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_AGENT_USER TO ROLE SD2_EMPLOYER_ACME;

-- Models: Lab 1 calls claude-haiku-4-5 in AI_COMPLETE. If it isn't hosted in
-- your region, allow cross-region inference (check step 6 first):
-- ALTER ACCOUNT SET CORTEX_ENABLED_CROSS_REGION = 'AWS_US';

-- ---------------------------------------------------------------------
-- 5. CoWork (optional, Lab 2 Part C2)
--    Only if your account has a CoWork object. Lets the lab role attach
--    its agent so it shows up in CoWork. Otherwise ACCOUNTADMIN runs
--    the ALTER SNOWFLAKE INTELLIGENCE ... ADD AGENT line in Lab 2.
-- ---------------------------------------------------------------------
SHOW SNOWFLAKE INTELLIGENCES;
-- GRANT MODIFY ON SNOWFLAKE INTELLIGENCE <name_from_above> TO ROLE SD2_LAB_ROLE;

-- =====================================================================
-- 6. VERIFY - every row should say OK
-- =====================================================================
USE ROLE SD2_LAB_ROLE;
USE WAREHOUSE SD2_LAB_WH;

-- 6a. Roles, warehouse, database, schemas exist and the lab role can use them
SELECT 'database owned by SD2_LAB_ROLE' AS check_name,
       IFF(COUNT(*) = 1, 'OK', 'MISSING') AS status
FROM SIDECAR_SNOWDAY2.INFORMATION_SCHEMA.DATABASES
WHERE database_name = 'SIDECAR_SNOWDAY2' AND database_owner = 'SD2_LAB_ROLE'
UNION ALL
SELECT 'schemas LAB, MEMBER360, AGENTS, GOVERNANCE',
       IFF(COUNT(*) = 4, 'OK', 'MISSING: ' || (4 - COUNT(*)))
FROM SIDECAR_SNOWDAY2.INFORMATION_SCHEMA.SCHEMATA
WHERE schema_name IN ('LAB', 'MEMBER360', 'AGENTS', 'GOVERNANCE')
UNION ALL
SELECT 'warehouse SD2_LAB_WH in use', IFF(CURRENT_WAREHOUSE() = 'SD2_LAB_WH', 'OK', 'MISSING');

-- 6b. AI functions work for the lab role (Lab 1 Part A, Lab 2 agent)
SELECT 'AI_CLASSIFY' AS check_name,
       IFF(AI_CLASSIFY('My card was declined', ['billing', 'technical']):labels[0]::STRING = 'billing', 'OK', 'CHECK') AS status
UNION ALL
SELECT 'AI_COMPLETE claude-haiku-4-5',
       IFF(LENGTH(AI_COMPLETE('claude-haiku-4-5', 'Reply with the word OK'))> 0, 'OK', 'CHECK');
-- If this errors with "model unavailable" -> enable cross-region (step 4).
-- If it errors with "insufficient privileges" -> CORTEX_USER grant (step 4).

-- 6c. ML model creation works (Lab 1 Parts B and C). Creates and drops a tiny model.
ALTER SESSION SET AUTOCOMMIT = TRUE;
CREATE OR REPLACE TEMPORARY TABLE SIDECAR_SNOWDAY2.LAB.SETUP_CHECK AS
SELECT DATEADD(DAY, SEQ4(), '2026-01-01'::DATE)::TIMESTAMP_NTZ AS ts, SEQ4() + 10 AS v
FROM TABLE(GENERATOR(ROWCOUNT => 14));
CREATE OR REPLACE SNOWFLAKE.ML.FORECAST SIDECAR_SNOWDAY2.LAB.SETUP_CHECK_MODEL(
  INPUT_DATA => TABLE(SIDECAR_SNOWDAY2.LAB.SETUP_CHECK),
  TIMESTAMP_COLNAME => 'ts', TARGET_COLNAME => 'v',
  CONFIG_OBJECT => {'evaluate': FALSE});
SELECT 'ML FORECAST' AS check_name, IFF(COUNT(*) = 2, 'OK', 'CHECK') AS status
FROM TABLE(SIDECAR_SNOWDAY2.LAB.SETUP_CHECK_MODEL!FORECAST(FORECASTING_PERIODS => 2));
DROP SNOWFLAKE.ML.FORECAST IF EXISTS SIDECAR_SNOWDAY2.LAB.SETUP_CHECK_MODEL;

-- 6d. Consumer roles can use Cortex agents and the warehouse (Lab 2 Part D)
USE ROLE ACCOUNTADMIN;
SHOW GRANTS TO ROLE SD2_EMPLOYER_ACME;   -- expect: CORTEX_AGENT_USER database role, USAGE on SD2_LAB_WH
SHOW GRANTS TO ROLE SD2_CONTACT_CENTER;  -- same
-- Object grants for the consumer roles (agent, semantic view, search, tables)
-- are made in Lab 2 Part D, after those objects exist.

-- =====================================================================
-- 7. DOCUMENT STAGE for Lab 1 Part A
--    Internal stage with server-side encryption + directory table
--    (both required for AI_PARSE_DOCUMENT / AI_EXTRACT on files).
-- =====================================================================
USE ROLE SD2_LAB_ROLE;
CREATE STAGE IF NOT EXISTS SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS
  DIRECTORY  = (ENABLE = TRUE)
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
  COMMENT = 'Snowday 2 Lab 1: synthetic provider invoices, EOBs, receipts, clinical note';

-- ---------------------------------------------------------------------
-- 8. MANUAL STEP: upload the 8 PDFs from lab_docs/pdfs/ to the stage
-- ---------------------------------------------------------------------
-- Option A - Snowsight (no tools needed):
--   1. Catalog > Database Explorer > SIDECAR_SNOWDAY2 > LAB > Stages > CLAIM_DOCS
--   2. Click "+ Files" (top right), drag in all 8 PDFs from lab_docs/pdfs/, Upload
--
-- Option B - Snowflake CLI, from the folder that contains lab_docs/:
--   snow stage copy "lab_docs/pdfs/*.pdf" @SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS --role SD2_LAB_ROLE
--
-- Option C - SnowSQL / PUT (local client only, not Snowsight worksheets):
--   PUT file://lab_docs/pdfs/*.pdf @SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS AUTO_COMPRESS = FALSE;
--
-- Then refresh the directory table and confirm 8 files:
ALTER STAGE SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS REFRESH;
SELECT 'documents on stage' AS check_name,
       IFF(COUNT(*) = 8, 'OK', 'UPLOAD PDFs: found ' || COUNT(*) || ' of 8') AS status
FROM DIRECTORY(@SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS);
-- Optional: regenerate the PDFs with  python3 lab_docs/generate_docs.py  (needs reportlab)

-- =====================================================================
-- TEARDOWN (after both labs)
-- =====================================================================
-- USE ROLE ACCOUNTADMIN;
-- ALTER SNOWFLAKE INTELLIGENCE <cowork_object> DROP AGENT SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT;  -- if added
-- DROP DATABASE IF EXISTS SIDECAR_SNOWDAY2;
-- DROP WAREHOUSE IF EXISTS SD2_LAB_WH;
-- DROP ROLE IF EXISTS SD2_CONTACT_CENTER;
-- DROP ROLE IF EXISTS SD2_EMPLOYER_ACME;
-- DROP ROLE IF EXISTS SD2_LAB_ROLE;
