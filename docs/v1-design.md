# V1 design: order database to raw layer

| Part | Status |
|---|---|
| Simulated order database (`source` schema) | Done |
| Data generator with known defects | Done |
| Landing table `raw.orders` | Done |
| Incremental ingestion | Done |

## 1. Source model

```mermaid
erDiagram
    ZONES ||--o{ DRIVERS : "current zone"
    ZONES ||--o{ ORDERS : "drop-off zone"
    CUSTOMERS ||--o{ ORDERS : places
    DRIVERS |o--o{ ORDERS : delivers

    ZONES {
        int zone_id PK
        text zone_name UK
        text city
        numeric area_km2
        numeric centroid_lat
        numeric centroid_lon
    }
    CUSTOMERS {
        int customer_id PK
        text customer_name
        text phone
        timestamp created_at
    }
    DRIVERS {
        int driver_id PK
        text driver_name
        date hire_date
        int current_zone_id FK
        boolean is_active
    }
    ORDERS {
        bigint order_id PK
        int customer_id FK
        int driver_id FK "nullable"
        int zone_id FK
        timestamp pickup_time "nullable"
        timestamp promised_time
        timestamp delivered_time "nullable"
        text status
        int items_ordered
        int items_delivered "nullable"
        numeric pickup_lat
        numeric pickup_lon
        numeric dropoff_lat
        numeric dropoff_lon
        numeric delivery_fee "nullable"
        timestamp created_at
        timestamp updated_at
    }
```

Constraints, indexes and the `updated_at` trigger are defined in [01_source_tables.sql](../sql/01_source_tables.sql). The reasoning is in [ADR-002](decisions/002-source-schema-design.md).

## 2. Generated data

[generate_source_data.py](../scripts/generate_source_data.py) creates 12 zones, 80 drivers, 20,000 customers and 100,000 orders from 2026-07-01 to 2026-09-28, plus the matching driver schedules ([ADR-008](decisions/008-schedule-ingestion.md)). The same seed always gives the same data. Built-in patterns:

| Pattern | Behaviour |
|---|---|
| Peak hours | Orders created at 11:00–12:59 and 18:00–19:59 are 8 points more likely to be late |
| Zones | Thu Duc, Binh Tan and Quan 12 are 6–7 points more likely to be late; small central zones 0–2 |
| Drivers | Orders go to a driver on shift, in about 90% of cases from the same zone |
| In-flight orders | About 40% of orders from the last day are still open |
| Incomplete deliveries | About 4% of delivered orders are missing items |
| Distance | Pickup is 0.5–8 km from drop-off; drop-off falls in a circle with the zone's area |

Eight kinds of defects are then injected into orders and customers, and seven into the schedule files: see [injected_defects.md](injected_defects.md).

## 3. Raw table

`raw.orders` has the same business columns as `source.orders`, without foreign keys, CHECKs or NOT NULLs (except the primary key), plus:

| Column | Purpose |
|---|---|
| `_ingested_at` | When the row was last written to raw (timezone-aware) |
| `_batch_id` | The pipeline run that wrote it; required |
| `_source_system` | Origin system, `orders_db` by default |

See [02_raw_tables.sql](../sql/02_raw_tables.sql) and [ADR-004](decisions/004-raw-layer.md).

## 4. Ingestion

```mermaid
flowchart LR
    S["source.orders"] -->|"updated_at >= watermark - 15 min"| P["load_orders.py<br/>adds load metadata"]
    P -->|"upsert on order_id"| R["raw.orders"]
```

[load_orders.py](../ingestion/load_orders.py) does the following in a single transaction:

1. Read the watermark: the highest `updated_at` in `raw.orders`. If the table is empty, load everything.
2. Extract rows from 15 minutes before the watermark. `updated_at` is set when a transaction starts, so an order committed late can carry a timestamp older than the watermark.
3. Upsert on `order_id`. Reprocessed rows are overwritten, not duplicated.
4. Log the batch id, watermark, rows read, rows written and duration.

If a run fails, nothing is written and the watermark does not move. Running it again is the recovery.

Verified with the default data, using [raw_orders.sql](../sql/checks/raw_orders.sql) to compare both tables:

| Scenario | Result |
|---|---|
| First load | 100,000 rows in about 8 seconds (NFR-5 target: 15 minutes) |
| Run again without changes | 3 rows reprocessed from the overlap; business data and row count unchanged |
| One order updated, one created | Both picked up by the next run |
| Failure while writing the first load | Raw stays empty; the next run loads everything |
| Order committed after a newer one was already loaded | Picked up by the next run because of the overlap |

## 5. Known limitations

- Customers are not loaded to raw, because no business question needs them. Zones and drivers were added in V3.
- An order committed more than 15 minutes after its transaction started can be missed.
- The watermark comes from the raw table. After the source is regenerated, raw must be emptied first (see the [README](../README.md#local-setup)).
- Hard deletes in the source are not detected by an `updated_at` watermark.
- Raw keeps only the latest version of each order.
- The generator produces one fixed snapshot, not a continuing daily feed. Incremental loads are tested by updating source rows.
