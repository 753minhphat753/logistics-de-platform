# ADR-002: Source schema design

**Status:** Accepted · 2026-10-22, updated 2026-12-19 · Relates to FR-1

## Context

The platform needs a realistic operational order database that enforces integrity and supports incremental extraction.

## Decision

Four tables in the `source` schema: `zones`, `customers`, `drivers`, `orders`.

- **Timestamps are naive Vietnam local time (UTC+7).** Many domestic systems work this way, and it gives staging a real conversion to UTC to do. Defaults and the trigger convert `now()` explicitly, because the database server may run in UTC.
- **NULL means "not yet".** `driver_id`, `pickup_time`, `delivered_time` and `items_delivered` are nullable because open orders do not have them. `delivery_fee` is nullable so that missing fees can occur.
- **Status is `TEXT` with a CHECK**, which is easier to change than a PostgreSQL ENUM.
- **A trigger maintains `updated_at`**, which is indexed and used as the incremental watermark.

Updated 2026-12-19: added item counts (needed for OTIF), order coordinates (distance and cost) and zone centroids (weather lookup). The requirements called for these columns but the first version lacked them.

## Alternatives

| Option | Why not |
|---|---|
| `TIMESTAMPTZ` | Safer in a real system, but hides the timezone problem this project is meant to handle |
| Soft-delete flag | Orders end as `DELIVERED`, `FAILED` or `CANCELLED`; they are not deleted |
| Full reload without `updated_at` | Does not scale and would not exercise incremental loading |

## Consequences

- Orders always reference existing customers, zones and drivers.
- Orders with an unknown driver cannot be simulated. Instead, some orders have a driver who was not on shift ([ADR-008](008-schedule-ingestion.md)).
