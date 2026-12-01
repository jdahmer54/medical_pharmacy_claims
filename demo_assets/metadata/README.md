# Metadata: Medical & Pharmacy Claims Experience

Semantic metadata for the `medical_pharmacy_claims_experience` demo bundle, rendered from `catalog.yaml` by
`scripts/emit_metadata.py`. `catalog.yaml` is the source of truth. Change it and
re-render; never edit the rendered files.

## For agents

Read `catalog.yaml` (or `catalog.json`) first. `agent_context` holds the standing
rules for querying this data, including what "now" means. `metrics` holds every
KPI's exact formula and aggregation behavior. `nlqs` maps each demo question to
the metrics, dimensions and filters that answer it.

## Loading each target

| Target | File | How to load |
|---|---|---|
| databricks comments | `../databricks/05_metadata.sql` | No `load.sh` in this bundle. From the bundle root: `run databricks/05_metadata.sql in a Databricks SQL editor or notebook on a SQL warehouse` |
| databricks tags | `../databricks/06_tags.sql` | Optional, same way after 05_metadata.sql; needs tag privileges. |
| dbt | `dbt/sources.yml` | Copy into a dbt project's `models/`; `dbt test --select source:medical_pharmacy_claims_experience` runs the data tests. |
| OSI | `osi/medical_pharmacy_claims_experience.osi.yaml` | Import with any OSI-compatible tool. |
| Atlan | `atlan/` | Crawl the warehouse into Atlan first, then: `python atlan/load_atlan.py --help`. |
| Anything else | `catalog.json` | Read directly. |

## Not checked against data

This metadata was written without the bundle's data (backfilled from the model repo and its
docs). Column names and types were checked against the DDL; category values, row counts and
expected values were not checked against the warehouse.
