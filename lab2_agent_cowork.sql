-- =====================================================================
-- Sidecar Snowday 2 - LAB 2: Contact Center Agent over Member 360 data
--   Part A  Member 360 data + benefit documents (synthetic)
--   Part B  Semantic view (structured) + Cortex Search (unstructured)
--   Part C  Cortex Agent that uses both; add it to CoWork
--   Part D  Role-based permissions: same agent, different answers per role
--   Part E  Agent lifecycle: versions, aliases, promote QA -> PROD
--   Part F  Slack / Teams: what to set up (reference)
--
-- Prereq: lab0_setup.sql has run (roles, warehouse, database, schemas, Cortex grants).
-- All data is synthetic. No PHI. Teardown at the bottom.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 0. CONTEXT (no ACCOUNTADMIN needed; setup lives in lab0_setup.sql)
-- ---------------------------------------------------------------------
USE ROLE SD2_LAB_ROLE;
USE WAREHOUSE SD2_LAB_WH;
USE SCHEMA SIDECAR_SNOWDAY2.MEMBER360;

-- =====================================================================
-- PART A. DATA
-- =====================================================================

-- A1. Members (240 synthetic members across 4 employers + individual market)
CREATE OR REPLACE TABLE MEMBERS AS
WITH g AS (SELECT SEQ4() AS n FROM TABLE(GENERATOR(ROWCOUNT => 240)))
SELECT
  'M' || LPAD(n + 10001, 6, '0')                                                     AS member_id,
  ARRAY_CONSTRUCT('Ava','Liam','Mia','Noah','Zoe','Eli','Ivy','Owen','Ruby','Leo','Nora','Jack')[n % 12]::STRING AS first_name,
  ARRAY_CONSTRUCT('Rivera','Chen','Patel','Brooks','Nguyen','Hayes','Kim','Lopez','Grant','Shah')[n % 10]::STRING   AS last_name,
  ARRAY_CONSTRUCT('FL','TX','AZ','OH')[n % 4]::STRING                                 AS state,
  DECODE(n % 4, 0, ARRAY_CONSTRUCT('Tampa','Miami','Orlando')[n % 3],
                1, ARRAY_CONSTRUCT('Austin','Dallas','Houston')[n % 3],
                2, ARRAY_CONSTRUCT('Phoenix','Tucson','Mesa')[n % 3],
                   ARRAY_CONSTRUCT('Columbus','Cleveland','Cincinnati')[n % 3])::STRING AS city,
  ARRAY_CONSTRUCT('Acme Logistics','Brightpath Schools','Harbor Foods','Summit Dental Group','Individual')[n % 5]::STRING AS employer_group,
  IFF(n % 5 = 4, 'ACA Individual', IFF(n % 3 = 0, 'Employer Gold', 'Employer Silver'))  AS plan,
  DATEADD(DAY, -(n * 7 % 900), '2026-10-01'::DATE)                                    AS enrollment_date,
  IFF(n % 5 = 4, 4500, IFF(n % 3 = 0, 1000, 2500))                                    AS annual_deductible,
  ROUND((n * 37 % 100) / 100.0 * IFF(n % 5 = 4, 4500, IFF(n % 3 = 0, 1000, 2500)), 2) AS deductible_met_ytd
FROM g;

-- A2. Benefit Amounts: fixed amount Sidecar pays per service, by metro.
--     If the member pays less, they keep the difference.
CREATE OR REPLACE TABLE BENEFIT_AMOUNTS (
  procedure_code STRING, procedure_name STRING, service_category STRING,
  city STRING, state STRING, benefit_amount NUMBER(10,2)
);
INSERT INTO BENEFIT_AMOUNTS
SELECT p.code, p.name, p.cat, c.city, c.state,
       ROUND(p.base * c.factor, 0)
FROM (SELECT column1 code, column2 name, column3 cat, column4 base FROM VALUES
        ('73721','MRI lower extremity joint w/o contrast','Imaging',     640),
        ('72148','MRI lumbar spine w/o contrast',         'Imaging',     690),
        ('74177','CT abdomen & pelvis with contrast',     'Imaging',     520),
        ('99213','Office visit, established, low',        'Professional',115),
        ('99214','Office visit, established, moderate',   'Professional',165),
        ('97110','Physical therapy, therapeutic exercise','Therapy',      45),
        ('29881','Knee arthroscopy / meniscectomy',       'Surgery',    4200),
        ('45378','Colonoscopy, diagnostic',               'Outpatient', 1150),
        ('80053','Comprehensive metabolic panel',         'Lab',          18),
        ('99285','Emergency visit, high severity',        'Emergency',  1350)) p
CROSS JOIN (SELECT column1 city, column2 state, column3 factor FROM VALUES
        ('Tampa','FL',1.00),('Miami','FL',1.12),('Orlando','FL',0.97),
        ('Austin','TX',1.04),('Dallas','TX',1.02),('Houston','TX',0.99),
        ('Phoenix','AZ',0.96),('Tucson','AZ',0.92),('Mesa','AZ',0.94),
        ('Columbus','OH',0.90),('Cleveland','OH',0.93),('Cincinnati','OH',0.91)) c;

-- A3. Member claims (~1,900 claims, Jan 2025 - Sep 2026)
CREATE OR REPLACE TABLE MEMBER_CLAIMS AS
WITH g AS (SELECT SEQ4() AS n FROM TABLE(GENERATOR(ROWCOUNT => 1900))),
base AS (
  SELECT n,
         'M' || LPAD(ABS(HASH(n, 'member')) % 240 + 10001, 6, '0') AS member_id,
         ARRAY_CONSTRUCT('73721','72148','74177','99213','99214','97110','29881','45378','80053','99285',
                         '99213','99214','97110','80053','99213')[ABS(HASH(n, 'proc')) % 15]::STRING AS procedure_code,
         DATEADD(DAY, ABS(HASH(n, 'date')) % 638, '2025-01-01'::DATE) AS service_date
  FROM g
)
SELECT
  'CLM-' || LPAD(b.n + 500001, 7, '0')                     AS claim_id,
  b.member_id, b.service_date, b.procedure_code,
  ba.procedure_name, ba.service_category,
  ARRAY_CONSTRUCT('Sunrise Orthopedics','Lakeside Family Medicine','Desert Imaging Center','Coastal Physical Therapy',
                  'Hill Country Surgical','Valley Cardiology','Gulf Coast Lab','Mercy General')[ABS(HASH(n, 'prov')) % 8]::STRING AS provider_name,
  ba.benefit_amount,
  ROUND(ba.benefit_amount * (0.70 + (ABS(HASH(n, 'paid')) % 70) / 100.0), 2) AS member_paid_to_provider,   -- 70%..139% of benefit
  ba.benefit_amount                                               AS sidecar_paid,
  GREATEST(ba.benefit_amount - ROUND(ba.benefit_amount * (0.70 + (ABS(HASH(n, 'paid')) % 70) / 100.0), 2), 0) AS member_savings,
  ARRAY_CONSTRUCT('Paid','Paid','Paid','Paid','Paid','Paid','Pending','Denied','Paid','In Appeal')[ABS(HASH(n, 'status')) % 10]::STRING AS claim_status
FROM base b
JOIN MEMBERS m ON m.member_id = b.member_id
JOIN BENEFIT_AMOUNTS ba ON ba.procedure_code = b.procedure_code AND ba.city = m.city;

SELECT COUNT(*) FROM MEMBER_CLAIMS;   -- expect 1,900

-- A3b. Each member's local Benefit Amounts (members x benefit schedule for their city).
--      Gives the semantic view an explicit member -> Benefit Amount join path.
CREATE OR REPLACE VIEW MEMBER_BENEFITS AS
SELECT m.member_id, b.procedure_code, b.procedure_name, b.service_category,
       b.city, b.state, b.benefit_amount
FROM MEMBERS m JOIN BENEFIT_AMOUNTS b ON b.city = m.city;

-- A4. Benefit documents / FAQs (what contact center reps look up today)
CREATE OR REPLACE TABLE BENEFIT_DOCS (doc_id STRING, title STRING, plan STRING, content STRING);
INSERT INTO BENEFIT_DOCS VALUES
('DOC-01','How Benefit Amounts work','All','Every covered service has a Benefit Amount: a fixed dollar amount Sidecar Health pays for that service in your area. You can see any licensed provider. If the provider charges less than the Benefit Amount, you keep the difference. If they charge more, you pay the difference. Look up Benefit Amounts in the app before you book.'),
('DOC-02','Paying for care with the Sidecar Health card','All','Use your Sidecar Health Visa card to pay at the time of service. The card is funded with the Benefit Amount for the service. If the provider charges more, the remaining balance is charged to your personal payment method on file.'),
('DOC-03','Submitting a receipt for reimbursement','All','If you paid with a personal card, submit an itemized receipt in the app within 180 days of the date of service. The receipt must show the provider name, provider NPI, date of service, procedure (CPT) code and amount paid. Reimbursements are processed within 5 business days of a complete submission.'),
('DOC-04','Emergency care and out-of-network ER visits','All','Emergency care is covered at any hospital. For true emergencies, the No Surprises Act protects members from balance billing at out-of-network emergency facilities. If an ER claim was reduced because the facility was out of network, members can file an appeal within 180 days.'),
('DOC-05','Filing an appeal','All','To appeal a claim decision, submit the appeal form in the app or call member services within 180 days of the decision. Include the claim ID and any supporting records. Standard appeals are decided within 30 days; urgent appeals within 72 hours.'),
('DOC-06','Adding a newborn or dependent','Employer Gold, Employer Silver','You have 30 days from the birth, adoption or marriage to add a dependent. Coverage is retroactive to the event date. You will need the dependent''s date of birth; the Social Security number can be provided later.'),
('DOC-07','Deductibles by plan','All','Employer Gold has a $1,000 annual deductible. Employer Silver has a $2,500 annual deductible. ACA Individual has a $4,500 annual deductible. Preventive care is covered before the deductible on all plans.'),
('DOC-08','Physical therapy coverage','Employer Gold, Employer Silver','Physical therapy is covered up to 30 visits per plan year. Each visit uses the Benefit Amount for the procedure codes billed. A referral is not required.'),
('DOC-09','Premium changes','All','Premiums can change at renewal or when you add or remove dependents. Employer plan premiums are set by your employer. For billing questions, members can use the Billing section of the app or ask member services to open a billing ticket.'),
('DOC-10','Prior authorization','All','Sidecar Health does not require prior authorization for most services. Inpatient admissions and certain surgeries such as knee arthroscopy should be pre-registered so the member can see the Benefit Amount in advance.');

-- =====================================================================
-- PART B. SEMANTIC VIEW (structured) + CORTEX SEARCH (unstructured)
-- =====================================================================

-- B1. Semantic view: one business definition for Analyst, agents, CoWork, BI
CREATE OR REPLACE SEMANTIC VIEW SIDECAR_SNOWDAY2.MEMBER360.MEMBER_360_SV
  TABLES (
    members AS SIDECAR_SNOWDAY2.MEMBER360.MEMBERS
      PRIMARY KEY (member_id)
      WITH SYNONYMS = ('member', 'insured', 'subscriber')
      COMMENT = 'One row per member, with plan, employer group and deductible status',
    claims AS SIDECAR_SNOWDAY2.MEMBER360.MEMBER_CLAIMS
      PRIMARY KEY (claim_id)
      WITH SYNONYMS = ('claim', 'visit', 'service')
      COMMENT = 'One row per paid, pending, denied or appealed claim',
    benefits AS SIDECAR_SNOWDAY2.MEMBER360.MEMBER_BENEFITS
      PRIMARY KEY (member_id, procedure_code)
      WITH SYNONYMS = ('Benefit Amount', 'price', 'what Sidecar pays')
      COMMENT = 'Fixed Benefit Amount Sidecar pays per procedure in the member''s city'
  )
  RELATIONSHIPS (
    claims_to_members   AS claims (member_id) REFERENCES members,
    benefits_to_members AS benefits (member_id) REFERENCES members
  )
  FACTS (
    claims.sidecar_paid_fact    AS sidecar_paid,
    claims.member_savings_fact  AS member_savings,
    claims.member_paid_fact     AS member_paid_to_provider,
    benefits.benefit_amount_fact AS benefit_amount
  )
  DIMENSIONS (
    members.member_id       AS members.member_id,
    members.member_name     AS first_name || ' ' || last_name WITH SYNONYMS = ('name'),
    members.state           AS members.state,
    members.city            AS members.city,
    members.employer_group  AS employer_group WITH SYNONYMS = ('employer', 'group', 'company'),
    members.plan            AS plan WITH SYNONYMS = ('plan type', 'product'),
    members.annual_deductible AS annual_deductible,
    members.deductible_met_ytd AS deductible_met_ytd,
    claims.claim_id         AS claim_id,
    claims.service_date     AS service_date,
    claims.service_month    AS DATE_TRUNC('MONTH', service_date),
    claims.service_quarter  AS 'Q' || QUARTER(service_date) || ' ' || YEAR(service_date)
      WITH SYNONYMS = ('quarter') COMMENT = 'e.g. Q2 2026',
    claims.procedure_code   AS claims.procedure_code WITH SYNONYMS = ('CPT', 'CPT code'),
    claims.procedure_name   AS claims.procedure_name,
    claims.service_category AS claims.service_category,
    claims.provider_name    AS provider_name WITH SYNONYMS = ('provider', 'facility', 'doctor'),
    claims.claim_status     AS claim_status WITH SYNONYMS = ('status'),
    benefits.procedure_code AS benefits.procedure_code,
    benefits.procedure_name AS benefits.procedure_name,
    benefits.benefit_category AS benefits.service_category
  )
  METRICS (
    claims.total_sidecar_paid   AS SUM(claims.sidecar_paid_fact) WITH SYNONYMS = ('total paid', 'spend', 'cost'),
    claims.total_member_savings AS SUM(claims.member_savings_fact) WITH SYNONYMS = ('savings', 'money members kept'),
    claims.claim_count          AS COUNT(claims.claim_id) WITH SYNONYMS = ('number of claims', 'utilization', 'visits'),
    claims.utilizing_members    AS COUNT(DISTINCT claims.member_id)
      COMMENT = 'Members with at least one claim in the period',
    members.member_count        AS COUNT(members.member_id) WITH SYNONYMS = ('enrollment', 'members'),
    benefits.avg_benefit_amount AS AVG(benefits.benefit_amount_fact) WITH SYNONYMS = ('Benefit Amount')
  )
  COMMENT = 'Member 360 for the Sidecar contact center and employer analytics (synthetic Snowday data)';

-- Try it directly
SELECT * FROM SEMANTIC_VIEW(
  SIDECAR_SNOWDAY2.MEMBER360.MEMBER_360_SV
  DIMENSIONS members.employer_group
  METRICS claims.claim_count, claims.total_sidecar_paid
) ORDER BY total_sidecar_paid DESC;

-- B2. Cortex Search over benefit docs (managed embeddings + hybrid search)
CREATE OR REPLACE CORTEX SEARCH SERVICE SIDECAR_SNOWDAY2.MEMBER360.BENEFIT_DOCS_SEARCH
  ON content
  ATTRIBUTES title, plan
  WAREHOUSE = SD2_LAB_WH
  TARGET_LAG = '1 day'
  AS SELECT doc_id, title, plan, content FROM SIDECAR_SNOWDAY2.MEMBER360.BENEFIT_DOCS;

-- Try it directly
SELECT PARSE_JSON(SNOWFLAKE.CORTEX.SEARCH_PREVIEW(
  'SIDECAR_SNOWDAY2.MEMBER360.BENEFIT_DOCS_SEARCH',
  '{"query": "how long do I have to submit a receipt", "columns": ["title","content"], "limit": 2}'
)):results AS results;

-- =====================================================================
-- PART C. THE AGENT
-- =====================================================================
CREATE OR REPLACE AGENT SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT
  COMMENT = 'Snowday demo: answers member questions from Member 360 data + benefit docs'
  PROFILE = '{"display_name": "Sidecar Contact Center Assistant"}'
  FROM SPECIFICATION
  $$
  models:
    orchestration: auto
  orchestration:
    budget:
      seconds: 60
      tokens: 32000
  instructions:
    system: "You help Sidecar Health contact center reps and employer analysts. Data is synthetic."
    orchestration: >
      Use Member360 for anything about members, claims, spend, savings, utilization or Benefit Amounts.
      Use BenefitDocs for policy, process, deadlines and how-to questions.
      For 'what is my Benefit Amount for X near me', look up the member's city, then the Benefit Amount
      for that procedure in that city. Combine both tools when a question needs data and policy.
    response: >
      Be concise. Lead with the answer. Quote dollar amounts with $ and no cents unless needed.
      When citing policy, name the document title. Never invent a Benefit Amount.
    sample_questions:
      - question: "What is the Benefit Amount for a knee MRI for member M010005?"
      - question: "Member M010042 says their ER claim was reduced. What is the status and what are their options?"
      - question: "What was Acme Logistics' claim count and total paid in Q2 2026, by service category?"
      - question: "Which providers have the most denied or in-appeal claims this year?"
  tools:
    - tool_spec:
        type: "cortex_analyst_text_to_sql"
        name: "Member360"
        description: "Members, claims, spend, member savings, utilization and Benefit Amounts by procedure and city"
    - tool_spec:
        type: "cortex_search"
        name: "BenefitDocs"
        description: "Sidecar Health benefit policies, FAQs, reimbursement, appeals and enrollment rules"
    - tool_spec:
        type: "data_to_chart"
        name: "data_to_chart"
        description: "Charts for trends and comparisons"
  tool_resources:
    Member360:
      semantic_view: "SIDECAR_SNOWDAY2.MEMBER360.MEMBER_360_SV"
      execution_environment:
        type: "warehouse"
        warehouse: "SD2_LAB_WH"
    BenefitDocs:
      search_service: "SIDECAR_SNOWDAY2.MEMBER360.BENEFIT_DOCS_SEARCH"
      max_results: 4
      title_column: "title"
      id_column: "doc_id"
  $$;

-- C1. Test from SQL (same API CoWork, Teams and Slack apps call). Returns just the answer text.
WITH r AS (
  SELECT TRY_PARSE_JSON(SNOWFLAKE.CORTEX.DATA_AGENT_RUN(
    'SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT',
    $${"messages":[{"role":"user","content":[{"type":"text",
       "text":"What is the Benefit Amount for a knee MRI (73721) for member M010005, and how do Benefit Amounts work?"}]}]}$$
  )) AS resp)
SELECT LISTAGG(f.value:text::STRING, '') AS answer
FROM r, LATERAL FLATTEN(r.resp:content) f
WHERE f.value:type::STRING = 'text';
-- Expect: $717 (Miami) + explanation citing "How Benefit Amounts work".
-- Full trace (tools, SQL, citations): SELECT the resp column instead.

-- C2. Make it show up in CoWork (only needed if your account has a CoWork object;
--     with no CoWork object, users see every agent they have USAGE on)
-- SHOW SNOWFLAKE INTELLIGENCES;
-- USE ROLE ACCOUNTADMIN;
-- ALTER SNOWFLAKE INTELLIGENCE SNOWFLAKE_INTELLIGENCE_OBJECT_DEFAULT
--   ADD AGENT SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT;
-- USE ROLE SD2_LAB_ROLE;

-- =====================================================================
-- PART D. ROLE-BASED PERMISSIONS: same agent, different answers
-- =====================================================================

-- D1. Governance objects (in a real account these live in a GOVERNANCE schema
--     owned by a governance role, per Snowday 1)
CREATE SCHEMA IF NOT EXISTS SIDECAR_SNOWDAY2.GOVERNANCE;
CREATE OR REPLACE TABLE SIDECAR_SNOWDAY2.GOVERNANCE.ROLE_EMPLOYER_ACCESS (role_name STRING, employer_group STRING);
INSERT INTO SIDECAR_SNOWDAY2.GOVERNANCE.ROLE_EMPLOYER_ACCESS VALUES
  ('SD2_EMPLOYER_ACME', 'Acme Logistics');

-- Row policy: contact center + lab admin see everyone; other roles only their mapped group
CREATE OR REPLACE ROW ACCESS POLICY SIDECAR_SNOWDAY2.GOVERNANCE.RAP_EMPLOYER
  AS (grp STRING) RETURNS BOOLEAN ->
    IS_ROLE_IN_SESSION('SD2_CONTACT_CENTER')
    OR IS_ROLE_IN_SESSION('SD2_LAB_ROLE')
    OR EXISTS (SELECT 1 FROM SIDECAR_SNOWDAY2.GOVERNANCE.ROLE_EMPLOYER_ACCESS m
               WHERE m.employer_group = grp AND IS_ROLE_IN_SESSION(m.role_name));

-- Masking: only contact center + lab admin see member names; everyone else (incl. employers) gets ***
CREATE OR REPLACE MASKING POLICY SIDECAR_SNOWDAY2.GOVERNANCE.MASK_MEMBER_NAME
  AS (val STRING) RETURNS STRING ->
    CASE WHEN IS_ROLE_IN_SESSION('SD2_CONTACT_CENTER') OR IS_ROLE_IN_SESSION('SD2_LAB_ROLE')
         THEN val ELSE '***' END;

ALTER TABLE SIDECAR_SNOWDAY2.MEMBER360.MEMBERS
  ADD ROW ACCESS POLICY SIDECAR_SNOWDAY2.GOVERNANCE.RAP_EMPLOYER ON (employer_group);
ALTER TABLE SIDECAR_SNOWDAY2.MEMBER360.MEMBERS MODIFY COLUMN first_name
  SET MASKING POLICY SIDECAR_SNOWDAY2.GOVERNANCE.MASK_MEMBER_NAME;
ALTER TABLE SIDECAR_SNOWDAY2.MEMBER360.MEMBERS MODIFY COLUMN last_name
  SET MASKING POLICY SIDECAR_SNOWDAY2.GOVERNANCE.MASK_MEMBER_NAME;

-- Claims inherit the employer filter through a policy on member_id
CREATE OR REPLACE ROW ACCESS POLICY SIDECAR_SNOWDAY2.GOVERNANCE.RAP_EMPLOYER_BY_MEMBER
  AS (mid STRING) RETURNS BOOLEAN ->
    EXISTS (SELECT 1 FROM SIDECAR_SNOWDAY2.MEMBER360.MEMBERS m WHERE m.member_id = mid);
ALTER TABLE SIDECAR_SNOWDAY2.MEMBER360.MEMBER_CLAIMS
  ADD ROW ACCESS POLICY SIDECAR_SNOWDAY2.GOVERNANCE.RAP_EMPLOYER_BY_MEMBER ON (member_id);

-- D2. Grants: least privilege. Consumers get USAGE on the agent and
--     only the objects its tools touch. No CREATE anywhere.
GRANT USAGE ON DATABASE SIDECAR_SNOWDAY2 TO ROLE SD2_CONTACT_CENTER;
GRANT USAGE ON DATABASE SIDECAR_SNOWDAY2 TO ROLE SD2_EMPLOYER_ACME;
GRANT USAGE ON SCHEMA SIDECAR_SNOWDAY2.MEMBER360 TO ROLE SD2_CONTACT_CENTER;
GRANT USAGE ON SCHEMA SIDECAR_SNOWDAY2.MEMBER360 TO ROLE SD2_EMPLOYER_ACME;
GRANT USAGE ON SCHEMA SIDECAR_SNOWDAY2.AGENTS    TO ROLE SD2_CONTACT_CENTER;
GRANT USAGE ON SCHEMA SIDECAR_SNOWDAY2.AGENTS    TO ROLE SD2_EMPLOYER_ACME;

GRANT SELECT ON ALL TABLES IN SCHEMA SIDECAR_SNOWDAY2.MEMBER360 TO ROLE SD2_CONTACT_CENTER;
GRANT SELECT ON ALL TABLES IN SCHEMA SIDECAR_SNOWDAY2.MEMBER360 TO ROLE SD2_EMPLOYER_ACME;
GRANT SELECT ON ALL VIEWS  IN SCHEMA SIDECAR_SNOWDAY2.MEMBER360 TO ROLE SD2_CONTACT_CENTER;
GRANT SELECT ON ALL VIEWS  IN SCHEMA SIDECAR_SNOWDAY2.MEMBER360 TO ROLE SD2_EMPLOYER_ACME;
GRANT SELECT ON SEMANTIC VIEW SIDECAR_SNOWDAY2.MEMBER360.MEMBER_360_SV TO ROLE SD2_CONTACT_CENTER;
GRANT SELECT ON SEMANTIC VIEW SIDECAR_SNOWDAY2.MEMBER360.MEMBER_360_SV TO ROLE SD2_EMPLOYER_ACME;
GRANT USAGE ON CORTEX SEARCH SERVICE SIDECAR_SNOWDAY2.MEMBER360.BENEFIT_DOCS_SEARCH TO ROLE SD2_CONTACT_CENTER;
GRANT USAGE ON CORTEX SEARCH SERVICE SIDECAR_SNOWDAY2.MEMBER360.BENEFIT_DOCS_SEARCH TO ROLE SD2_EMPLOYER_ACME;
GRANT USAGE ON AGENT SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT TO ROLE SD2_CONTACT_CENTER;
GRANT USAGE ON AGENT SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT TO ROLE SD2_EMPLOYER_ACME;

-- D3. Prove it: same query, two roles
USE ROLE SD2_CONTACT_CENTER;
USE SECONDARY ROLES NONE;   -- so only this role counts
SELECT employer_group, COUNT(*) AS members, MAX(first_name || ' ' || last_name) AS sample_name
FROM SIDECAR_SNOWDAY2.MEMBER360.MEMBERS GROUP BY 1 ORDER BY 1;     -- 5 groups, real names

USE ROLE SD2_EMPLOYER_ACME;
USE SECONDARY ROLES NONE;
SELECT employer_group, COUNT(*) AS members, MAX(first_name || ' ' || last_name) AS sample_name
FROM SIDECAR_SNOWDAY2.MEMBER360.MEMBERS GROUP BY 1 ORDER BY 1;     -- Acme only, names masked

-- D4. Same question to the agent as the employer role: only Acme comes back
WITH r AS (
  SELECT TRY_PARSE_JSON(SNOWFLAKE.CORTEX.DATA_AGENT_RUN(
    'SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT',
    $${"messages":[{"role":"user","content":[{"type":"text",
       "text":"What was total paid and claim count by employer group in Q2 2026?"}]}]}$$
  )) AS resp)
SELECT LISTAGG(f.value:text::STRING, '') AS answer
FROM r, LATERAL FLATTEN(r.resp:content) f
WHERE f.value:type::STRING = 'text';

USE ROLE SD2_LAB_ROLE;
USE SECONDARY ROLES ALL;

-- Note for CoWork / Teams / Slack: sessions start with the user's DEFAULT_ROLE.
-- ALTER USER <rep>      SET DEFAULT_ROLE = SD2_CONTACT_CENTER DEFAULT_WAREHOUSE = SD2_LAB_WH;
-- ALTER USER <employer> SET DEFAULT_ROLE = SD2_EMPLOYER_ACME  DEFAULT_WAREHOUSE = SD2_LAB_WH
--                         ALLOWED_INTERFACES = (SNOWFLAKE_INTELLIGENCE);   -- CoWork only

-- =====================================================================
-- PART E. AGENT LIFECYCLE: versions, aliases, promote without drop/recreate
-- =====================================================================
-- Why: CREATE OR REPLACE AGENT drops grants, CoWork attachment and history.
-- Use versions: edit LIVE -> COMMIT -> point an alias -> move DEFAULT on purpose.
USE SCHEMA SIDECAR_SNOWDAY2.AGENTS;

SHOW VERSIONS IN AGENT CONTACT_CENTER_AGENT;          -- CREATE AGENT already made VERSION$1 + an editable LIVE

-- E1. Pin everyone to VERSION$1 (otherwise DEFAULT follows each new commit)
ALTER AGENT CONTACT_CENTER_AGENT SET DEFAULT_VERSION = 'VERSION$1';
ALTER AGENT CONTACT_CENTER_AGENT MODIFY VERSION VERSION$1 SET ALIAS = production;

-- E2. Iterate on LIVE (change the response style), then commit it as the candidate
--     (MODIFY LIVE VERSION replaces the whole spec, so send the full spec)
ALTER AGENT CONTACT_CENTER_AGENT MODIFY LIVE VERSION SET SPECIFICATION =
  $$
  models:
    orchestration: auto
  instructions:
    system: "You help Sidecar Health contact center reps and employer analysts. Data is synthetic."
    orchestration: >
      Use Member360 for members, claims, spend, savings, utilization or Benefit Amounts.
      Use BenefitDocs for policy, process, deadlines and how-to questions.
    response: >
      Answer in at most 3 sentences, then add a line 'Suggested reply to member:' with a
      one-sentence script the rep can read aloud.
  tools:
    - tool_spec:
        type: "cortex_analyst_text_to_sql"
        name: "Member360"
        description: "Members, claims, spend, member savings, utilization and Benefit Amounts"
    - tool_spec:
        type: "cortex_search"
        name: "BenefitDocs"
        description: "Sidecar Health benefit policies and FAQs"
  tool_resources:
    Member360:
      semantic_view: "SIDECAR_SNOWDAY2.MEMBER360.MEMBER_360_SV"
      execution_environment:
        type: "warehouse"
        warehouse: "SD2_LAB_WH"
    BenefitDocs:
      search_service: "SIDECAR_SNOWDAY2.MEMBER360.BENEFIT_DOCS_SEARCH"
      max_results: 4
      title_column: "title"
      id_column: "doc_id"
  $$;
ALTER AGENT CONTACT_CENTER_AGENT COMMIT COMMENT = 'v2: suggested-reply script';
ALTER AGENT CONTACT_CENTER_AGENT MODIFY VERSION VERSION$2 SET ALIAS = candidate;

-- E3. Test the candidate by alias (prod users still on VERSION$1)
WITH r AS (
  SELECT TRY_PARSE_JSON(SNOWFLAKE.CORTEX.DATA_AGENT_RUN(
    'SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT!CANDIDATE',
    $${"messages":[{"role":"user","content":[{"type":"text",
       "text":"Member M010042 asks how long they have to appeal a reduced ER claim."}]}]}$$
  )) AS resp)
SELECT LISTAGG(f.value:text::STRING, '') AS candidate_answer
FROM r, LATERAL FLATTEN(r.resp:content) f
WHERE f.value:type::STRING = 'text';     -- ends with 'Suggested reply to member:'

SHOW VERSIONS IN AGENT CONTACT_CENTER_AGENT;          -- VERSION$1 (PRODUCTION), VERSION$2 (CANDIDATE)

-- E4. Promote: move the alias and the default. Grants, CoWork attachment untouched.
ALTER AGENT CONTACT_CENTER_AGENT MODIFY VERSION VERSION$2 SET ALIAS = production;
ALTER AGENT CONTACT_CENTER_AGENT SET DEFAULT_VERSION = 'VERSION$2';
-- Roll back = point DEFAULT_VERSION back to 'VERSION$1'.
-- Next iteration: ALTER AGENT CONTACT_CENTER_AGENT ADD LIVE VERSION FROM LAST;

SHOW GRANTS ON AGENT CONTACT_CENTER_AGENT;             -- still there

-- E5. From Git / CI (reference): CI copies the merged agent_spec.yaml to a stage, then
-- ALTER AGENT CONTACT_CENTER_AGENT ADD VERSION FROM @AGENT_SPECS/release_v3 COMMENT = 'PR #123';
-- (fails if a LIVE version exists - CI-managed agents shouldn't keep one)

-- =====================================================================
-- PART F. SLACK / TEAMS (reference - not run in the lab)
-- =====================================================================
-- Microsoft Teams / M365 Copilot: native app "Snowflake Cortex Agents" (AppSource).
--   Needs Entra admin consent + an EXTERNAL_OAUTH security integration; runs as the
--   user's DEFAULT_ROLE, so the row/masking policies above apply in Teams too.
-- Slack: built on the same Cortex Agents REST API (POST /api/v2/databases/<db>/schemas/<s>/agents/<a>:run).
--   Pattern: Slack Bolt app -> OAuth/PAT for the user -> agent :run -> post answer to the thread.
--   Same rule: the agent runs as the Snowflake identity you call it with. Use per-user OAuth,
--   not one shared service token, or every Slack user sees what the service user sees.

-- =====================================================================
-- TEARDOWN
-- =====================================================================
-- USE ROLE ACCOUNTADMIN;
-- ALTER SNOWFLAKE INTELLIGENCE SNOWFLAKE_INTELLIGENCE_OBJECT_DEFAULT DROP AGENT SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT;  -- if added
-- DROP DATABASE IF EXISTS SIDECAR_SNOWDAY2;
-- DROP ROLE IF EXISTS SD2_CONTACT_CENTER;
-- DROP ROLE IF EXISTS SD2_EMPLOYER_ACME;
-- (Lab 1 teardown drops SD2_LAB_ROLE and SD2_LAB_WH)
