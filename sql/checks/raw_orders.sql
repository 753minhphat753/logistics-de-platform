-- Compares raw.orders with source.orders. Read-only.
-- Right after a load, the last three columns must be 0.

SELECT COUNT(s.order_id) AS source_rows,
       COUNT(r.order_id) AS raw_rows,
       COUNT(*) FILTER (WHERE r.order_id IS NULL) AS missing_in_raw,
       COUNT(*) FILTER (WHERE s.order_id IS NULL) AS only_in_raw,
       COUNT(*) FILTER (
           WHERE to_jsonb(s) <> to_jsonb(r) - '_ingested_at' - '_batch_id' - '_source_system'
       ) AS different_rows
FROM source.orders s
FULL JOIN raw.orders r USING (order_id);

-- Rows last written by each batch
SELECT _batch_id, COUNT(*) AS orders, MAX(_ingested_at) AS ingested_at
FROM raw.orders GROUP BY _batch_id ORDER BY ingested_at;
