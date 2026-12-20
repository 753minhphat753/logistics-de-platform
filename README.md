# Logistics DE Platform

A data engineering project that consolidates order, weather, driver-schedule and GPS data into a star-schema warehouse to track on-time delivery, cost and driver performance for a last-mile delivery company.

**Status:** V1 complete. Orders are generated in a simulated operational database and loaded incrementally into the raw layer. Next is V2: weather and driver schedules.

## Business problem

Delivery data is scattered across an order database, exported driver schedules and unused GPS logs. Teams calculate "on time" differently, and they learn about struggling zones and cost overruns too late to act. The platform provides one trusted dataset with one definition per KPI, refreshed automatically, where bad data is recorded instead of silently corrupting reports.

| Stakeholder | Example question |
|---|---|
| Operations | Which zones have an on-time rate below their own normal level today? |
| Finance | Which zones cost more per order than the city-wide average? |
| Customer service | Was there bad weather in the zone when this order was delivered? |
| Management | Is OTIF (on-time, in-full) improving over the last 12 weeks? |

## Data sources

| Source | Format | Load frequency | Origin | Status |
|---|---|---|---|---|
| Order database | PostgreSQL tables | Daily, incremental | Simulated | Built |
| Weather API (Open-Meteo or similar) | JSON over REST | Hourly | Real public API | V2 |
| Driver schedules | CSV | Per day or shift | Simulated | V2 |
| Driver GPS events | JSON / CSV files | Micro-batch, 5–15 min | Simulated | V7 |

Simulated results demonstrate pipeline engineering, not real-world logistics performance.

## Target architecture

```mermaid
flowchart LR
    S1["Order DB"] -->|daily| R
    S2["Weather API"] -->|hourly| R
    S3["Driver schedules"] -->|daily| R
    S4["GPS files"] -->|"every 5-15 min"| R
    R["Raw<br/>data as received<br/>+ load metadata"] --> ST["Staging<br/>typed, deduplicated,<br/>UTC, quality-checked"]
    ST -->|rejected rows| ERR["Error table"]
    ST --> W["Warehouse<br/>star schema"]
    W --> V["SQL views<br/>and dashboard"]
```

- **Raw** accepts everything the source sends and is never cleaned in place, so later steps can be re-run without querying the source again.
- **Staging** standardises the data and routes invalid rows to an error table with a reason.
- **Warehouse** holds `fact_delivery` and its dimensions, and keeps driver-to-zone history that the source overwrites.

All layers are schemas in a single PostgreSQL database.

## Roadmap

| Version | Scope | Status |
|---|---|---|
| V0 | Requirements, KPI definitions, architecture | Done |
| V1 | Order database and generator; incremental ingestion to raw | Done |
| V2 | Weather and driver-schedule ingestion; warehouse ERD | Next |
| V3 | Staging, initial warehouse, delivery metrics, SQL views | Planned |
| V4 | Full dimensional model with SCD Type 2 drivers | Planned |
| V5 | Airflow orchestration, retries, alerts | Planned |
| V6 | Data quality framework and error table | Planned |
| V7 | GPS micro-batch processing with PySpark | Planned |
| V8 | Docker Compose, automated tests, CI | Planned |
| V9 | Cloud proof of concept | Planned |

## Repository layout

```
config/db.py                      Database connection, configured by .env
scripts/check_connection.py       Checks the connection and schemas
scripts/generate_source_data.py   Generates the simulated order database
ingestion/load_orders.py         Loads new and changed orders into raw
sql/00-02_*.sql                   Schemas and tables, run in order
sql/checks/                       Constraint test, data profiling, raw-vs-source comparison
docs/                             Requirements, design and decisions
```

Folders for later stages are added when their code is written.

## Local setup

Requires Python 3.11 and Docker. Commands are for Windows PowerShell, run from the repository root.

```powershell
# 1. Python environment
python -m venv .venv
.venv\Scripts\activate
pip install -r requirements.txt

# 2. Configuration: set POSTGRES_PASSWORD in .env after copying
copy .env.example .env

# 3. PostgreSQL 15 (credentials are read from .env)
docker run -d --name logistics-postgres --env-file .env -p 5432:5432 -v logistics_pgdata:/var/lib/postgresql/data postgres:15-alpine

# 4. Schemas and tables
Get-Content sql/00_schemas.sql, sql/01_source_tables.sql, sql/02_raw_tables.sql | docker exec -i logistics-postgres psql -U postgres -d logistics
python scripts/check_connection.py

# 5. Source data: 100,000 orders with known defects (add --no-defects for clean data)
python scripts/generate_source_data.py --reset

# 6. Load new and changed orders into raw; safe to run repeatedly
python ingestion/load_orders.py

# 7. Checks
Get-Content sql/checks/source_constraints.sql | docker exec -i logistics-postgres psql -U postgres -d logistics
Get-Content sql/checks/source_profiling.sql | docker exec -i logistics-postgres psql -U postgres -d logistics
Get-Content sql/checks/raw_orders.sql | docker exec -i logistics-postgres psql -U postgres -d logistics
```

After regenerating the source data, empty the raw table before loading again. Otherwise the old watermark makes the pipeline skip the new data without an error:

```powershell
docker exec logistics-postgres psql -U postgres -d logistics -c "TRUNCATE raw.orders"
```

The table scripts use `CREATE TABLE IF NOT EXISTS`, so they do not change tables that already exist. After a schema change, drop and recreate them. This deletes the data in both schemas:

```powershell
docker exec logistics-postgres psql -U postgres -d logistics -c "DROP SCHEMA source, raw CASCADE"
```

Then repeat steps 4–7.

## Documentation

- [Requirements](docs/requirements.md): business questions, KPI definitions, sources, scope
- [V1 design](docs/v1-design.md): source and raw data model, ingestion design
- [Injected defects](docs/injected_defects.md): the known errors in the generated data
- Decisions: [001 Micro-batch over streaming](docs/decisions/001-micro-batch-vs-streaming.md) · [002 Source schema](docs/decisions/002-source-schema-design.md) · [003 Synthetic data](docs/decisions/003-synthetic-data-strategy.md) · [004 Raw layer](docs/decisions/004-raw-layer.md) · [005 Local environment](docs/decisions/005-local-environment.md)
