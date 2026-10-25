# ADR-004 — Raw Layer Design, Metadata Lineage & Deduplication Strategy

**Status:** Accepted  
**Date:** 2026-10-25  
**Deciders:** Solo developer (portfolio project)  
**Related requirements:** FR-1, FR-5, NFR-1, NFR-4, Section 10 (Raw layer spec), Checklist Ngày 7

---

## 1. Context

In a modern ELT (Extract-Load-Transform) data architecture, the **Raw Layer** (also called Landing or Bronze layer) serves as the persistent landing zone for data extracted from upstream systems. 

For Version 1 of this platform, operational order data is extracted from the OLTP database (`source.orders`) and ingested into the data platform repository (`raw.orders`).

Two critical architectural tensions must be addressed:
1. **Schema Strictness vs. Pipeline Resilience:** Operational databases enforce relational integrity (Foreign Keys, CHECK constraints, NOT NULL constraints). If the raw layer mirrors these strict constraints, any anomalous, corrupted, or out-of-order record generated at the source will cause the ingestion pipeline to crash, halting data flow for the entire business.
2. **Idempotency & Deduplication (NFR-1):** Ingestion pipelines must be safely replayable. When scheduled batches fail midway, or when incremental loads use an overlapping watermark window (e.g. 15-minute lookback to capture late updates), the pipeline will read duplicate records. The storage design of the raw layer directly dictates how idempotency is guaranteed.

---

## 2. Decision

We establish the Raw Layer design for `raw.orders` with the following architectural choices:

### 2.1 Unconstrained "Forgiving" Schema
- **No Foreign Keys:** `raw.orders` does NOT define `REFERENCES` to `zones`, `drivers`, or `customers`. Data can be loaded even if master records are missing or delayed.
- **No Domain CHECK Constraints:** Business constraints (such as `status IN (...)` or `delivery_fee >= 0`) are deliberately omitted.
- **Permissive Nullability:** All operational columns (except the primary key) are `NULL`-able.
- **Wide Data Types:** Columns use data types wide enough to absorb malformed inputs (e.g. `TEXT` for status, unconstrained `NUMERIC(10,2)` for fee).
- **Rationale:** The raw layer's sole responsibility is **high-fidelity landing** of raw data as it was received. Data cleaning, validation, and rejection into error tables belong strictly to the downstream **Staging Layer** (FR-12, V6).

### 2.2 Standard Ingestion Metadata Columns
Every table in the raw schema is augmented with three mandatory audit/lineage columns:
1. `_ingested_at TIMESTAMP NOT NULL DEFAULT now()`: UTC/local capture timestamp when the record was written into the raw layer. Provides temporal auditability independent of business event times.
2. `_batch_id TEXT`: A unique identifier (UUID or execution date string, e.g. `batch_20261025_090000`) assigned to the pipeline execution run. Enables tracing rows back to specific pipeline logs and orchestrator runs.
3. `_source_system TEXT NOT NULL DEFAULT 'orders_db'`: Origin system tag (e.g. `'orders_db'`, `'weather_api'`, `'gps_telemetry'`). Prepares the platform for multi-source data federation.

### 2.3 Deduplication Strategy: Upsert based on `order_id`
- We define `order_id BIGINT PRIMARY KEY` on `raw.orders`.
- The Week 4 ingestion pipeline will execute an **Upsert** (`INSERT ... ON CONFLICT (order_id) DO UPDATE SET ...`).
- **Trade-off Analysis:**
  - *Option A — Upsert by `order_id` (CHOSEN):*
    - *Pros:* Guarantees storage-level idempotency; bounded table growth (matches the exact distinct order count of the source); clean analytical comparisons between `source` and `raw`; simple querying without requiring `ROW_NUMBER() OVER (PARTITION BY order_id ORDER BY _ingested_at DESC)` in staging.
    - *Cons:* Overwrites intermediate status transitions occurring between batch runs (e.g. `CREATED` overwritten by `DELIVERED`).
  - *Option B — Append-Only with `_batch_id`:*
    - *Pros:* Retains complete snapshot history of every state change extracted by every batch run.
    - *Cons:* Table size grows continuously with every overlapping watermark execution; requires mandatory deduplication views downstream before any downstream join or aggregation; adds storage overhead in local development.
- **Selection Rationale:** In a micro-batch architecture using relational PostgreSQL storage for V1, the OLTP source itself only maintains current state in `source.orders`. Capturing state transition history is properly handled by event logs or dimensional SCD Type 2 modeling in the Warehouse (`dim_driver`, `fact_delivery` in V4). Upserting by `order_id` provides the cleanest, most performant idempotency foundation for V1.

### 2.4 Indexing Strategy
- **`idx_raw_orders_updated_at` on `raw.orders(updated_at)`:** Accelerates downstream Staging transformations that read incrementally from Raw using watermark tracking.
- **`idx_raw_orders_batch_id` on `raw.orders(_batch_id)`:** Accelerates lineage queries, batch monitoring, and potential batch-level audit operations.

### 2.5 Scope Isolation in V1
- In V1, only `raw.orders` is provisioned and ingested.
- Master data tables (`zones`, `customers`, `drivers`) are intentionally excluded from V1 ingestion. They represent slowly changing dimension data and will be introduced alongside dimensional modeling in V3/V4.

---

## 3. Considered Alternatives

### Alternative A: Streaming / CDC Ingestion into Append-Only Raw Topic
- *Description:* Using Debezium / Kafka to stream CDC events from PostgreSQL WAL into Kafka topics.
- *Why Rejected:* Explicitly declared out of scope in V0 (ADR-001). Adds infrastructure overhead incompatible with a focused 4-month single-developer timeline.

### Alternative B: Direct Ingestion into Clean Staging (Skipping Raw)
- *Description:* Extracting from `source.orders`, running data cleaning in memory, and writing directly to `staging.orders`.
- *Why Rejected:* Violates the fundamental data engineering principle of replayability. If transformation business rules change or a bug is discovered, data cannot be reprocessed without re-extracting from the production OLTP database (which may no longer hold historical records or may strain operational resources).

---

## 4. Consequences & Trade-offs

### Positive Consequences
- **Zero Pipeline Crashes on Bad Data:** Verified by test: malformed records (negative fees, invalid statuses, non-existent foreign keys) are captured without error.
- **Full Traceability:** Every row records when it was captured and which batch run produced it.
- **True Idempotency:** Overlapping watermark extractions seamlessly refresh existing records without introducing phantom duplicates.

### Negative Consequences / Trade-offs
- **Loss of Intra-day State History in Raw:** Re-running an upsert replaces previous raw attributes for that `order_id`. As noted, historical tracking is addressed at the Warehouse layer (V4) rather than raw landing.
