# ADR-007: Transform in SQL and rebuild the warehouse in full

**Status:** Accepted · 2026-12-20 · Relates to FR-6 to FR-8, FR-10, FR-11, NFR-1 · Resolves OQ-3, OQ-5, OQ-6, OQ-9

## Context

Raw data must become trusted KPIs. Orders can change after they were loaded, some are invalid, and weather may be missing.

## Decision

- **ELT (OQ-5):** data is already in PostgreSQL, so plain SQL files transform it there. Python only runs them in order and passes in the KPI parameters.
- **Full rebuild in one transaction:** every run recreates staging and the warehouse from raw. Corrected orders need no special handling (OQ-9), reruns are idempotent, and a failed run changes nothing.
- **Flag, do not delete:** `staging.orders` keeps every order and lists its problems in `quality_issues`. Only orders whose delivery time is missing or impossible are kept out of the fact table. The error table (FR-12) follows in V6.
- **Unknown member `-1`** for a missing driver or missing weather (OQ-9).
- **Open orders stay out of the fact table (OQ-6),** whose grain is a completed delivery. `v_late_open_orders` reads them from staging.
- **`grace_minutes` stays 0 (OQ-3)** until a stakeholder asks for something else. Parameters are in [config/parameters.py](../../config/parameters.py).
- **Weather is shifted to the hour it describes** in staging, as explained in [ADR-006](006-weather-ingestion.md).

## Alternatives

| Option | Why not |
|---|---|
| ETL in Python (pandas) | Moves data out of the database and back without a benefit at this size |
| dbt | A good fit for this layer, but another tool to learn and run for a handful of SQL files. Reconsider for the quality tests in V6 |
| Incremental fact loading | Faster, but must handle late corrections. A full rebuild takes seconds |

## Consequences

- Build time grows with total history, not with daily changes.
- Readers wait while a rebuild is running, because `TRUNCATE` locks the tables.
- Natural keys are used for now. SCD Type 2 in V4 needs a surrogate driver key, and then history that cannot be rebuilt from the latest raw version.

## Revisit when

A rebuild takes more than 5 minutes, or readers notice the lock.
