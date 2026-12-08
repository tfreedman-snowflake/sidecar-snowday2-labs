# Snowday 2 Labs: Cortex AI Functions, ML Functions & Cortex Agents

Hands-on labs for Snowflake Cortex AI Functions, ML Functions (forecasting + anomaly detection) and Cortex Agents / CoWork, built around a health-plan (payer) scenario.

**All data and documents are synthetic.** No real members, providers, claims or PHI.

## What's in here

| File | What it does | Run as |
|---|---|---|
| `lab0_setup.sql` | Roles, warehouse, database, schemas, Cortex grants and the document stage for both labs. Ends with OK/MISSING checks | `ACCOUNTADMIN` |
| `lab1_ai_ml_functions.sql` | **Part A** AI functions on PDFs (classify, extract fields and tables, parse, flag) and call transcripts · **Part B** forecast monthly PMPM for 48 series · **Part C** anomaly detection (optional) · **Part D** limitations and workarounds | `SD2_LAB_ROLE` |
| `lab2_agent_cowork.sql` | Member 360 data, semantic view, Cortex Search, a Cortex Agent, row and masking policies (same agent, different answers per role), agent versions and promotion | `SD2_LAB_ROLE` |
| `lab_docs/pdfs/` | 8 synthetic documents: 4 provider invoices, 2 EOBs, 1 member receipt, 1 clinical note | upload in setup step 8 |
| `lab_docs/generate_docs.py` | Recreates the PDFs (optional; needs `pip install reportlab`) | local Python |

## Prerequisites

- Snowflake **Enterprise** edition or higher (row access and masking policies)
- A role that can create roles, a warehouse and a database (e.g. `ACCOUNTADMIN`) for setup
- Cortex AI available in your region, or cross-region inference enabled (see `lab0_setup.sql` step 4)

## Run order

1. **`lab0_setup.sql`**: run top to bottom as `ACCOUNTADMIN`. Every check in step 6 should say `OK`.
2. **Upload the PDFs** (setup step 8) to `@SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS`, using any one of these:
   - **Snowsight:** Catalog > Database Explorer > SIDECAR_SNOWDAY2 > LAB > Stages > CLAIM_DOCS > **+ Files**, then drag in all 8 PDFs
   - **Snowflake CLI:** `snow stage copy "lab_docs/pdfs/*.pdf" @SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS --role SD2_LAB_ROLE`
   - **SnowSQL:** `PUT file://lab_docs/pdfs/*.pdf @SIDECAR_SNOWDAY2.LAB.CLAIM_DOCS AUTO_COMPRESS = FALSE;`

   Then re-run the last two statements of step 8. The check should report 8 files.
3. **`lab1_ai_ml_functions.sql`**: ~5 minutes on an XS warehouse (forecast training takes 1–2 minutes).
4. **`lab2_agent_cowork.sql`**: ~5 minutes.

Each file has the expected results written as comments next to the queries.

## Teardown

```sql
USE ROLE ACCOUNTADMIN;
DROP DATABASE IF EXISTS SIDECAR_SNOWDAY2;
DROP WAREHOUSE IF EXISTS SD2_LAB_WH;
DROP ROLE IF EXISTS SD2_CONTACT_CENTER;
DROP ROLE IF EXISTS SD2_EMPLOYER_ACME;
DROP ROLE IF EXISTS SD2_LAB_ROLE;
```
If you added the agent to CoWork, detach it first: `ALTER SNOWFLAKE INTELLIGENCE <name> DROP AGENT SIDECAR_SNOWDAY2.AGENTS.CONTACT_CENTER_AGENT;`

## Docs

- [Cortex AI Functions](https://docs.snowflake.com/en/user-guide/snowflake-cortex/aisql)
- [AI Functions: Documents](https://docs.snowflake.com/en/user-guide/snowflake-cortex/ai-documents)
- [Forecasting](https://docs.snowflake.com/en/user-guide/ml-functions/forecasting) · [Anomaly Detection](https://docs.snowflake.com/en/user-guide/ml-functions/anomaly-detection)
- [Cortex Agents](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-agents)
