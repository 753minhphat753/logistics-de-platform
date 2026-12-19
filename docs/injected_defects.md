# Injected defects

[generate_source_data.py](../scripts/generate_source_data.py) corrupts a known number of rows so that the quality checks in V6 can be measured against an answer key. Counts are for the default settings.

| Defect | Condition | Rate | Rows |
|---|---|---|---|
| `DELIVERED_NO_TIME` | `status = 'DELIVERED' AND delivered_time IS NULL` | 2% | 2,000 |
| `DELIVERED_BEFORE_PICKUP` | `delivered_time < pickup_time` | 1% | 1,000 |
| `STATUS_TIME_MISMATCH` | `status <> 'DELIVERED' AND delivered_time IS NOT NULL` | 0.5% | 500 |
| `DRIVER_MISSING` | `driver_id IS NULL AND status NOT IN ('CREATED', 'CANCELLED')` | 1% | 1,000 |
| `FEE_MISSING` | `delivery_fee IS NULL` | 2% | 2,000 |
| `LATE_UPDATED` | `status = 'DELIVERED' AND updated_at - delivered_time > interval '1 day'` | 3% | 3,000 |
| `DUPLICATE_CUSTOMER` | Two customer ids share the same name and phone | 1% of customers | 200 |

- Each order has at most one defect, so every count can be checked independently.
- `LATE_UPDATED` rows are valid data that arrives late. They test the incremental load and should not be rejected.
- [source_profiling.sql](../sql/checks/source_profiling.sql) (queries 7 and 8) counts all seven.
- Counts are written to [injected_defects.json](injected_defects.json). The affected ids go to `data/defect_ids.json`, which is not committed.

## NULLs that are not defects

| Column | Legitimately NULL for |
|---|---|
| `driver_id` | `CREATED`, and `CANCELLED` before a driver was assigned |
| `pickup_time` | `CREATED`, `ASSIGNED`, `CANCELLED` |
| `delivered_time`, `items_delivered` | Every status except `DELIVERED` |
