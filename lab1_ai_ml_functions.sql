-- =====================================================================
-- Sidecar Snowday 2 - LAB 1: Cortex AI Functions + ML Functions
--   Part A  AI functions on claim documents (PDFs on a stage) + call transcripts
--   Part B  Forecast monthly PMPM by plan / state / service category
--   Part C  (Optional) Anomaly detection on the same data
--   Part D  Limitations & workarounds (consistency, large text)
--
-- Self-contained: all objects live in SIDECAR_SNOWDAY2 + role SD2_LAB_ROLE.
-- All data is synthetic. No PHI. Run top to bottom in a Snowsight worksheet.
-- Run time: ~5 min end to end on an XS warehouse (forecast training ~1-2 min).
-- Teardown at the bottom.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 0. PREREQ: run lab0_setup.sql first (roles, warehouse, database, Cortex grants)
-- ---------------------------------------------------------------------
USE ROLE SD2_LAB_ROLE;
USE WAREHOUSE SD2_LAB_WH;
USE SCHEMA SIDECAR_SNOWDAY2.LAB;
ALTER SESSION SET AUTOCOMMIT = TRUE;   -- required for ML model creation

-- =====================================================================
-- PART A. AI FUNCTIONS ON DOCUMENTS
--   8 synthetic PDFs uploaded to @CLAIM_DOCS in lab0_setup.sql step 8:
--     INV-1001  complete provider invoice (office visit + MRI)
--     INV-1002  incomplete invoice: no NPI, no diagnosis, no date of service
--     INV-1003  surgical facility statement, 4 lines
--     INV-1004  invoice that says it may duplicate an earlier claim
--     EOB-2001  another payer's EOB with a denied line (remark code N130)
--     EOB-2002  Sidecar EOB for an out-of-network ER visit
--     RCPT-3001 member cash receipt: no NPI, no codes
--     MR-4001   2-page orthopedic clinic note (medical record)
-- =====================================================================

-- ---------------------------------------------------------------------
-- A1. What's on the stage? (directory table = one row per file)
-- ---------------------------------------------------------------------
ALTER STAGE CLAIM_DOCS REFRESH;
SELECT relative_path, size, last_modified FROM DIRECTORY(@CLAIM_DOCS) ORDER BY 1;   -- expect 8

-- ---------------------------------------------------------------------
-- A2. AI_CLASSIFY on the FILE: what kind of document is this?
--     (routes a mixed inbox to the right next step)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE CLAIM_DOCS_TYPED AS
SELECT relative_path,
       AI_CLASSIFY(TO_FILE('@CLAIM_DOCS', relative_path),
         ['Provider invoice', 'Explanation of Benefits (EOB)', 'Member receipt', 'Medical record / clinical note']
       ):labels[0]::STRING AS doc_type
FROM DIRECTORY(@CLAIM_DOCS);

SELECT * FROM CLAIM_DOCS_TYPED ORDER BY doc_type, relative_path;

-- ---------------------------------------------------------------------
-- A3. AI_EXTRACT on the FILE: specific fields from invoices + receipts
--     You know the fields -> AI_EXTRACT reads the PDF directly (no parse step).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE CLAIM_DOCS_EXTRACTED AS
SELECT t.relative_path, t.doc_type,
  AI_EXTRACT(
    file => TO_FILE('@CLAIM_DOCS', t.relative_path),
    responseFormat => {
      'provider_name':   'What is the name of the provider or facility that issued this document?',
      'provider_npi':    'What is the 10-digit NPI of the billing provider or facility? Return null if none.',
      'member_id':       'What is the Sidecar Health member ID (starts with M)?',
      'date_of_service': 'What is the date of service in YYYY-MM-DD format? Return null if none.',
      'cpt_codes':       'List every CPT procedure code, comma separated. Return null if none.',
      'icd10_codes':     'List every ICD-10 diagnosis code, comma separated. Return null if none.',
      'total_billed':    'What is the total amount charged or billed, as a number?'
    }
  ):response AS f
FROM CLAIM_DOCS_TYPED t
WHERE t.doc_type IN ('Provider invoice', 'Member receipt');

-- Fields as columns. Missing values come back as the text 'None' -> turn into NULL.
CREATE OR REPLACE VIEW CLAIM_DOCS_FIELDS AS
SELECT relative_path, doc_type,
       f:provider_name::STRING                          AS provider_name,
       NULLIF(f:provider_npi::STRING, 'None')           AS provider_npi,
       f:member_id::STRING                              AS member_id,
       TRY_TO_DATE(NULLIF(f:date_of_service::STRING, 'None')) AS date_of_service,
       NULLIF(f:cpt_codes::STRING, 'None')              AS cpt_codes,
       NULLIF(f:icd10_codes::STRING, 'None')            AS icd10_codes,
       TRY_TO_NUMBER(REPLACE(f:total_billed::STRING, ',', ''), 12, 2) AS total_billed
FROM CLAIM_DOCS_EXTRACTED;

-- The decision is plain SQL on the extracted columns, with one rule per document type:
--   Provider invoice: a "clean claim" needs NPI + CPT + ICD-10 + date of service
--   Member receipt:   reimbursable only if itemized (provider NPI + CPT codes on it)
SELECT relative_path, doc_type, provider_npi, cpt_codes, icd10_codes, date_of_service, total_billed,
  CASE doc_type
    WHEN 'Provider invoice' THEN
      IFF(provider_npi IS NULL OR cpt_codes IS NULL OR icd10_codes IS NULL OR date_of_service IS NULL,
          'INCOMPLETE - return to provider', 'Ready to adjudicate')
    WHEN 'Member receipt' THEN
      IFF(provider_npi IS NULL OR cpt_codes IS NULL,
          'NOT ITEMIZED - ask member for itemized statement', 'Ready to reimburse')
  END AS status
FROM CLAIM_DOCS_FIELDS
ORDER BY doc_type, status, relative_path;
-- Expect: INV-1002 INCOMPLETE (no NPI / Dx / DOS); RCPT-3001 NOT ITEMIZED;
--         INV-1001, INV-1003, INV-1004 Ready to adjudicate

-- A3b. Tables inside documents: EOB service lines as arrays (one entry per line)
SELECT relative_path,
  AI_EXTRACT(
    file => TO_FILE('@CLAIM_DOCS', relative_path),
    responseFormat => {'schema': {'type': 'object', 'properties': {
      'claim_number': {'type': 'string', 'description': 'Claim number or claim ID'},
      'lines': {'type': 'object', 'description': 'Service lines table',
        'column_ordering': ['service', 'billed', 'paid', 'member_owes'],
        'properties': {
          'service':     {'type': 'array', 'description': 'Service or CPT description'},
          'billed':      {'type': 'array', 'description': 'Billed or charged amount'},
          'paid':        {'type': 'array', 'description': 'Amount the plan paid'},
          'member_owes': {'type': 'array', 'description': 'Member balance or amount member owes'}}}}}}
  ):response AS eob
FROM CLAIM_DOCS_TYPED
WHERE doc_type = 'Explanation of Benefits (EOB)';

-- ---------------------------------------------------------------------
-- A4. AI_PARSE_DOCUMENT: the whole document as text (LAYOUT keeps tables)
--     Use when you need the full text: search it, summarize it, ask yes/no questions.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE CLAIM_DOCS_PARSED AS
SELECT relative_path,
       AI_PARSE_DOCUMENT(TO_FILE('@CLAIM_DOCS', relative_path), {'mode': 'LAYOUT'}) AS parsed
FROM DIRECTORY(@CLAIM_DOCS);

SELECT relative_path,
       parsed:metadata:pageCount::INT          AS pages,
       LENGTH(parsed:content::STRING)          AS chars,
       parsed:content::STRING                  AS full_text   -- click a cell to see it all
FROM CLAIM_DOCS_PARSED ORDER BY 1;
-- Output is Markdown: headings (#), and tables as | col | col | rows.
-- Check EOB-2001: the service-line table, remark code N130 and the appeal notice
-- below the table are all in full_text.

-- A4b. Long document -> short summary (the 2-page clinical note)
SELECT relative_path, AI_SUMMARIZE(parsed:content::STRING) AS summary
FROM CLAIM_DOCS_PARSED
WHERE relative_path LIKE 'MR-%';

-- ---------------------------------------------------------------------
-- A5. AI_FILTER on the parsed text: yes/no review flags
--     One specific question per flag (a combined "A or B?" question misflags).
-- ---------------------------------------------------------------------
SELECT p.relative_path, t.doc_type,
  AI_FILTER(PROMPT('Does this document say the care was out-of-network? {0}', p.parsed:content::STRING))                       AS out_of_network,
  AI_FILTER(PROMPT('Does this document say it may be a duplicate of another claim? {0}', p.parsed:content::STRING))           AS possible_duplicate,
  AI_FILTER(PROMPT('Does this document show an insurance plan denying a service line or allowing $0 for it (for example with a remark code)? {0}',
                   p.parsed:content::STRING))                                                                                  AS has_denied_line
FROM CLAIM_DOCS_PARSED p JOIN CLAIM_DOCS_TYPED t USING (relative_path)
ORDER BY 1;
-- Expect: out_of_network = EOB-2002; possible_duplicate = INV-1004; has_denied_line = EOB-2001
-- Try it: change the denied-line question to 'Is any line paid $0?' and watch INV-1001
-- get flagged ("Payments $0.00" on the invoice). Wording matters.

-- A5b. Same function, WHERE style: keep only the matching documents
SELECT relative_path FROM CLAIM_DOCS_PARSED
WHERE AI_FILTER(PROMPT('Does this document say the care was out-of-network? {0}', parsed:content::STRING));
-- Expect 1 row: EOB-2002. SELECT style = flags you store; WHERE style = just the matches.

-- ---------------------------------------------------------------------
-- A6. Call transcripts: enrich the existing rubric-scoring workflow
--     (call reason, coaching summary, sentiment) - stored once, not recomputed
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE CALL_TRANSCRIPTS (
  call_id STRING, call_date DATE, agent_name STRING, rubric_score NUMBER, transcript STRING
);

INSERT INTO CALL_TRANSCRIPTS VALUES
('C-501','2026-10-01','Agent A',82,'Rep: Thanks for calling Sidecar Health, this is Dana. Member: Hi, I need an MRI on my knee and want to know what my Benefit Amount is before I book. Rep: Sure, can I get your member ID? ... Rep: For an MRI of the lower extremity in Tampa your Benefit Amount is $640. If you find a facility under that, you keep the difference. Member: Great, can you recommend a place? Rep: I can send you three options in the app. Member: Perfect, thanks.'),
('C-502','2026-10-01','Agent B',55,'Member: I was charged $6,300 for an ER visit and my claim was only partly paid. This is ridiculous. Rep: I understand. Let me look. Rep: The facility was out of network. Member: There was no other ER! Rep: I can file an appeal for you. Member: Why did nobody tell me this? Rep: I apologize. I will start the appeal now and email you a reference number.'),
('C-503','2026-10-02','Agent A',90,'Member: I submitted a receipt for an urgent care strep test but have not been reimbursed. Rep: I see it here. The receipt is missing the provider NPI and procedure code. Rep: If you upload an itemized receipt from the clinic we can process it within 5 business days. Member: Okay, I will call the clinic. Rep: I will add a note so the next rep knows. Anything else? Member: No, thank you.'),
('C-504','2026-10-03','Agent C',61,'Member: My employer said our plan changed and I do not know if my therapist is still covered. Rep: Um, let me check. Rep: Sorry, which therapist? Member: Physical therapy, Coastal PT. Rep: I think it is fine. Member: You think? Rep: Yes it should be covered. Member: Can you confirm? Rep: I will have to get back to you.'),
('C-505','2026-10-04','Agent B',74,'Member: I need to add my newborn to my plan. Rep: Congratulations! You have 30 days from birth to add a dependent. Rep: I can start that now; I will need the date of birth and the Social Security number when available. Member: She was born last week. Rep: Great, you are well within the window. I will email the form.'),
('C-506','2026-10-05','Agent C',48,'Member: Why is my premium higher this month? Rep: I do not handle billing. Member: Who does? Rep: You can call the main number. Member: I did call the main number, that is you. Rep: Oh. Let me transfer you. [call dropped]');

CREATE OR REPLACE TABLE CALL_TRANSCRIPTS_ENRICHED AS
SELECT
  call_id, call_date, agent_name, rubric_score,
  AI_CLASSIFY(transcript,
    ['Benefit Amount / price check', 'Claim denial or appeal', 'Reimbursement status',
     'Coverage question', 'Enrollment / dependents', 'Billing / premium'])
    :labels[0]::STRING                                        AS call_reason,
  AI_SENTIMENT(transcript):categories[0]:sentiment::STRING    AS overall_sentiment,
  AI_COMPLETE(
    model => 'claude-haiku-4-5',
    prompt => 'You are a contact center QA coach. Reply with exactly two lines, plain text, no markdown: "Did well: ..." and "Improve: ...". Max 25 words each. Transcript: ' || transcript,
    model_parameters => {'temperature': 0, 'max_tokens': 150}
  )::STRING                                                   AS coaching_note,
  AI_SUMMARIZE(transcript)                                    AS summary
FROM CALL_TRANSCRIPTS;

SELECT * FROM CALL_TRANSCRIPTS_ENRICHED ORDER BY rubric_score;

-- One answer across many rows (no context-window limit): themes for leadership
SELECT AI_AGG(transcript,
  'What are the top 3 reasons members call, and the most common coaching gap? Answer in 5 bullets.') AS themes
FROM CALL_TRANSCRIPTS;

-- =====================================================================
-- PART B. FORECASTING: monthly PMPM by plan / state / service category
-- =====================================================================

-- ---------------------------------------------------------------------
-- B1. Synthetic history: 36 months x 3 plans x 4 states x 4 categories
--     Built-in trend (~6%/yr), winter respiratory bump, Q4 deductible-met
--     surge, plan & state cost differences. Deterministic (no RANDOM()).
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE MONTHLY_CLAIMS_PMPM AS
WITH months AS (
  SELECT DATEADD(MONTH, SEQ4(), '2023-10-01'::DATE) AS month_start
  FROM TABLE(GENERATOR(ROWCOUNT => 36))
),
plans AS (
  SELECT column1 AS plan, column2 AS plan_factor, column3 AS members FROM VALUES
    ('Employer Gold', 1.15, 5200), ('Employer Silver', 1.00, 8400), ('ACA Individual', 0.90, 3900)
),
states AS (
  SELECT column1 AS state, column2 AS state_factor FROM VALUES
    ('FL', 1.05), ('TX', 1.00), ('AZ', 0.95), ('OH', 0.92)
),
cats AS (
  SELECT column1 AS service_category, column2 AS base_pmpm, column3 AS winter_amp FROM VALUES
    ('Inpatient', 135, 0.10), ('Outpatient', 110, 0.05), ('Professional', 95, 0.08), ('Pharmacy', 80, 0.03)
)
SELECT
  m.month_start,
  p.plan, s.state, c.service_category,
  p.plan || ' | ' || s.state || ' | ' || c.service_category              AS series_key,
  ROUND(p.members * (1 + 0.004 * DATEDIFF(MONTH, '2023-10-01', m.month_start))) AS member_months,
  ROUND(
      c.base_pmpm * p.plan_factor * s.state_factor
    * POWER(1.005, DATEDIFF(MONTH, '2023-10-01', m.month_start))                     -- ~6%/yr trend
    * (1 + c.winter_amp * COS(2 * PI() * (MONTH(m.month_start) - 1) / 12))           -- winter peak
    * (1 + IFF(MONTH(m.month_start) IN (11, 12), 0.06, 0))                           -- Q4 deductible-met surge
    * (1 + ((ABS(HASH(p.plan, s.state, c.service_category, m.month_start)) % 1000) / 1000.0 - 0.5) * 0.06)  -- +/-3% noise
  , 2)                                                                              AS pmpm
FROM months m CROSS JOIN plans p CROSS JOIN states s CROSS JOIN cats c;

-- Paid amount = PMPM x member months (useful for agents / dashboards later)
ALTER TABLE MONTHLY_CLAIMS_PMPM ADD COLUMN paid_amount NUMBER(14,2);
UPDATE MONTHLY_CLAIMS_PMPM SET paid_amount = pmpm * member_months;

SELECT COUNT(*) AS rows_, COUNT(DISTINCT series_key) AS series, MIN(month_start), MAX(month_start)
FROM MONTHLY_CLAIMS_PMPM;   -- expect 1,728 rows, 48 series, 2023-10-01 .. 2026-09-01

-- ---------------------------------------------------------------------
-- B2. Train one multi-series model (one call trains all 48 series)
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW PMPM_TRAIN AS
SELECT series_key, month_start::TIMESTAMP_NTZ AS ts, pmpm
FROM MONTHLY_CLAIMS_PMPM;

CREATE OR REPLACE SNOWFLAKE.ML.FORECAST PMPM_FORECAST_MODEL(
  INPUT_DATA        => TABLE(PMPM_TRAIN),
  SERIES_COLNAME    => 'series_key',
  TIMESTAMP_COLNAME => 'ts',
  TARGET_COLNAME    => 'pmpm',
  CONFIG_OBJECT     => {'ON_ERROR': 'SKIP'}
);

-- ---------------------------------------------------------------------
-- B3. Forecast the next 6 months with an 80% prediction interval
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE PMPM_FORECAST AS
SELECT
  series::STRING                       AS series_key,
  ts::DATE                             AS month_start,
  ROUND(forecast, 2)                   AS forecast_pmpm,
  ROUND(lower_bound, 2)                AS lower_pmpm,
  ROUND(upper_bound, 2)                AS upper_pmpm
FROM TABLE(PMPM_FORECAST_MODEL!FORECAST(
  FORECASTING_PERIODS => 6,
  CONFIG_OBJECT       => {'prediction_interval': 0.8}
));

-- Split the series key back into dimensions for reporting
CREATE OR REPLACE VIEW PMPM_ACTUAL_AND_FORECAST AS
SELECT month_start, plan, state, service_category, pmpm AS actual_pmpm,
       NULL::NUMBER(10,2) AS forecast_pmpm, NULL::NUMBER(10,2) AS lower_pmpm, NULL::NUMBER(10,2) AS upper_pmpm
FROM MONTHLY_CLAIMS_PMPM
UNION ALL
SELECT month_start,
       TRIM(SPLIT_PART(series_key, '|', 1)), TRIM(SPLIT_PART(series_key, '|', 2)), TRIM(SPLIT_PART(series_key, '|', 3)),
       NULL, forecast_pmpm, lower_pmpm, upper_pmpm
FROM PMPM_FORECAST;

-- Chart this one in Snowsight: x = MONTH_START, y = ACTUAL_PMPM + FORECAST_PMPM
SELECT month_start,
       SUM(actual_pmpm)   AS actual_pmpm,
       SUM(forecast_pmpm) AS forecast_pmpm,
       SUM(lower_pmpm)    AS lower_pmpm,
       SUM(upper_pmpm)    AS upper_pmpm
FROM PMPM_ACTUAL_AND_FORECAST
WHERE plan = 'Employer Silver' AND state = 'FL' AND service_category = 'Inpatient'
GROUP BY month_start ORDER BY month_start;

-- Rolled up: total PMPM (all service categories) by plan and state, next 6 months.
-- PMPM adds across categories; it does NOT add across states (use member-weighting for that).
SELECT plan, state,
       ROUND(SUM(IFF(month_start = '2026-10-01', forecast_pmpm, 0)), 2) AS oct_2026,
       ROUND(SUM(IFF(month_start = '2027-03-01', forecast_pmpm, 0)), 2) AS mar_2027,
       ROUND(SUM(forecast_pmpm) / 6, 2)                                 AS avg_next_6_mo
FROM PMPM_ACTUAL_AND_FORECAST
WHERE forecast_pmpm IS NOT NULL
GROUP BY plan, state
ORDER BY avg_next_6_mo DESC;

-- ---------------------------------------------------------------------
-- B4. How good is it? Cross-validated metrics + what drives it
-- ---------------------------------------------------------------------
-- Full output is ~7 metrics x 48 series. Look at MAPE (avg % error on held-out months):
SELECT series::STRING AS series_key, ROUND(metric_value * 100, 1) AS mape_pct
FROM TABLE(PMPM_FORECAST_MODEL!SHOW_EVALUATION_METRICS())
WHERE error_metric = 'MAPE'
ORDER BY metric_value DESC;          -- worst series first (expect ~1-13%)

-- Everything: CALL PMPM_FORECAST_MODEL!SHOW_EVALUATION_METRICS();
-- Note: EXPLAIN_FEATURE_IMPORTANCE() only returns rows when you train with
-- extra (exogenous) columns, e.g. member_months or a holiday flag.

-- =====================================================================
-- PART C. (OPTIONAL) ANOMALY DETECTION on the same data
-- =====================================================================

-- ---------------------------------------------------------------------
-- C1. New months arrive. We plant two problems:
--     - TX Outpatient (Employer Silver) jumps ~45% in Aug & Sep 2026 (billing pattern)
--     - AZ Pharmacy (ACA Individual) drops sharply in Sep 2026 (missing feed?)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE MONTHLY_CLAIMS_PMPM_RECENT AS
SELECT month_start::TIMESTAMP_NTZ AS ts, series_key,
       CASE
         WHEN series_key = 'Employer Silver | TX | Outpatient' AND month_start >= '2026-08-01' THEN ROUND(pmpm * 1.45, 2)
         WHEN series_key = 'ACA Individual | AZ | Pharmacy'    AND month_start =  '2026-09-01' THEN ROUND(pmpm * 0.40, 2)
         ELSE pmpm
       END AS pmpm
FROM MONTHLY_CLAIMS_PMPM
WHERE month_start >= '2026-04-01';

-- Train on everything BEFORE the recent window (detection data must come after training data)
CREATE OR REPLACE VIEW PMPM_ANOMALY_TRAIN AS
SELECT series_key, month_start::TIMESTAMP_NTZ AS ts, pmpm
FROM MONTHLY_CLAIMS_PMPM
WHERE month_start < '2026-04-01';

CREATE OR REPLACE SNOWFLAKE.ML.ANOMALY_DETECTION PMPM_ANOMALY_MODEL(
  INPUT_DATA        => TABLE(PMPM_ANOMALY_TRAIN),
  SERIES_COLNAME    => 'series_key',
  TIMESTAMP_COLNAME => 'ts',
  TARGET_COLNAME    => 'pmpm',
  LABEL_COLNAME     => ''
);

CREATE OR REPLACE TABLE PMPM_ANOMALIES AS
SELECT * FROM TABLE(PMPM_ANOMALY_MODEL!DETECT_ANOMALIES(
  INPUT_DATA        => TABLE(MONTHLY_CLAIMS_PMPM_RECENT),
  SERIES_COLNAME    => 'series_key',
  TIMESTAMP_COLNAME => 'ts',
  TARGET_COLNAME    => 'pmpm',
  CONFIG_OBJECT     => {'prediction_interval': 0.99}
));

-- Statistically unusual (expect ~10 rows, incl. small drifts)
SELECT series::STRING AS series_key, ts::DATE AS month, y AS actual_pmpm, ROUND(forecast, 2) AS expected_pmpm,
       ROUND(lower_bound, 2) AS lower, ROUND(upper_bound, 2) AS upper
FROM PMPM_ANOMALIES
WHERE is_anomaly
ORDER BY ABS(distance) DESC;

-- Statistically unusual AND material (>= 15% off expected). Expect exactly the
-- 3 planted rows: AZ Pharmacy drop, TX Outpatient spike (Aug + Sep).
SELECT series::STRING AS series_key, ts::DATE AS month, y AS actual_pmpm, ROUND(forecast, 2) AS expected_pmpm,
       ROUND((y - forecast) / forecast * 100, 1) AS pct_vs_expected
FROM PMPM_ANOMALIES
WHERE is_anomaly AND ABS(y - forecast) / forecast >= 0.15
ORDER BY ABS(y - forecast) / forecast DESC;

-- C2. Make it operational: a scheduled check + an alert (sketch, not run in lab)
-- CREATE ALERT PMPM_ANOMALY_ALERT WAREHOUSE = SD2_LAB_WH SCHEDULE = 'USING CRON 0 7 1 * * America/New_York'
--   IF (EXISTS (SELECT 1 FROM PMPM_ANOMALIES WHERE is_anomaly AND ts >= DATEADD(MONTH, -1, CURRENT_DATE())))
--   THEN CALL SYSTEM$SEND_EMAIL('my_email_int', 'analytics@sidecarhealth.com', 'PMPM anomalies', 'See PMPM_ANOMALIES');

-- =====================================================================
-- PART D. LIMITATIONS & WORKAROUNDS (talking points with runnable examples)
-- =====================================================================

-- D1. Consistency across runs: temperature 0 + structured output + store results once
SELECT AI_COMPLETE(
  model => 'claude-haiku-4-5',
  prompt => 'Classify the call reason for this transcript: ' || transcript,
  model_parameters => {'temperature': 0},
  response_format => {'type': 'json', 'schema': {'type': 'object',
      'properties': {'call_reason': {'type': 'string',
          'enum': ['price check', 'appeal', 'reimbursement', 'coverage', 'enrollment', 'billing']},
                     'confidence': {'type': 'string', 'enum': ['high', 'medium', 'low']}},
      'required': ['call_reason', 'confidence']}}
) AS structured_result
FROM CALL_TRANSCRIPTS LIMIT 3;

-- D2. Large text: check size first, then chunk
SELECT call_id,
       AI_COUNT_TOKENS('ai_complete', 'claude-haiku-4-5', transcript) AS tokens
FROM CALL_TRANSCRIPTS;

SELECT c.call_id, ch.index AS chunk_no, ch.value::STRING AS chunk
FROM CALL_TRANSCRIPTS c,
     LATERAL FLATTEN(SNOWFLAKE.CORTEX.SPLIT_TEXT_RECURSIVE_CHARACTER(c.transcript, 'none', 200, 20)) ch
WHERE c.call_id = 'C-501';

-- D3. Cost visibility for AI functions (ACCOUNT_USAGE, ~hours of latency)
-- SELECT * FROM SNOWFLAKE.ACCOUNT_USAGE.CORTEX_AI_FUNCTIONS_USAGE_HISTORY LIMIT 50;
-- (older view with similar data: CORTEX_AISQL_USAGE_HISTORY)

-- =====================================================================
-- TEARDOWN (run when finished)
-- =====================================================================
-- USE ROLE ACCOUNTADMIN;
-- DROP DATABASE IF EXISTS SIDECAR_SNOWDAY2;    -- also drops Lab 2 objects
-- DROP WAREHOUSE IF EXISTS SD2_LAB_WH;
-- DROP ROLE IF EXISTS SD2_LAB_ROLE;
