# ADR-004: Raw layer design

**Status:** Accepted · 2026-10-25, updated 2026-12-19 · Relates to FR-1, FR-5, NFR-1

## Context

The raw layer must accept bad records without failing the load, and loading the same rows twice must not create duplicates.

## Decision

- **No business constraints.** `raw.orders` has no foreign keys or CHECKs, and its business columns are nullable. Validation belongs to staging.
- **Load metadata on every row:** `_ingested_at`, `_batch_id`, `_source_system`.
- **Upsert on `order_id`.** Values are stored exactly as received, but a newer version of an order replaces the older one.

Updated 2026-12-19: `_ingested_at` is timezone-aware and `_batch_id` is required.

## Alternatives

| Option | Why not |
|---|---|
| Append every extracted version | Keeps history, but the table grows with every overlapping load and all readers must deduplicate |
| Change data capture with Kafka | Out of scope, see [ADR-001](001-micro-batch-vs-streaming.md) |
| Load directly into staging | A transformation bug could only be fixed by extracting from the source again |

## Consequences

- Reloading a period is safe, and row counts compare directly with the source.
- Staging and warehouse can be rebuilt from raw, but only from the **latest** version of each order. Status changes between loads are lost, and `_batch_id` shows only the last run that wrote a row.
- Values must still fit the column type. A text value in a numeric column would fail the load; this cannot happen with a PostgreSQL source but matters for the CSV and API sources in V2.

## Revisit when

A question needs the order's status history. Switch to append-only then, since overwritten versions cannot be recovered.
