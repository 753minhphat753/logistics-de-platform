-- Read-only profiling of the source tables. Expected values assume the default
-- generator settings (100,000 orders, seed 42).

-- 1. Row counts: zones 12, drivers 80, customers 20000, orders 100000
SELECT 'zones' AS t, COUNT(*) FROM source.zones
UNION ALL SELECT 'drivers', COUNT(*) FROM source.drivers
UNION ALL SELECT 'customers', COUNT(*) FROM source.customers
UNION ALL SELECT 'orders', COUNT(*) FROM source.orders;

-- 2. Status mix: DELIVERED about 93%, FAILED about 4%, CANCELLED about 3%, in-flight < 1%
SELECT status, COUNT(*) AS n, ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct
FROM source.orders GROUP BY status ORDER BY n DESC;

-- 3. Time range: 2026-07-01 to 2026-09-28
SELECT MIN(created_at), MAX(created_at) FROM source.orders;

-- 4. Overall on-time rate: about 80-87%
SELECT ROUND(100.0 * COUNT(*) FILTER (WHERE delivered_time <= promised_time)
       / COUNT(*) FILTER (WHERE delivered_time IS NOT NULL), 2) AS on_time_pct
FROM source.orders;

-- 5. Late rate by hour: hours 11, 12, 18, 19 about 8 points above the rest
SELECT EXTRACT(HOUR FROM created_at) AS hr,
       COUNT(*) AS n,
       ROUND(100.0 * COUNT(*) FILTER (WHERE delivered_time > promised_time) / COUNT(*), 1) AS late_pct
FROM source.orders WHERE status = 'DELIVERED'
GROUP BY hr ORDER BY hr;

-- 6. Late rate by zone: Thu Duc, Binh Tan, Quan 12 above Quan 5, Quan 10, Phu Nhuan
SELECT z.zone_name, COUNT(*) AS n,
       ROUND(100.0 * COUNT(*) FILTER (WHERE o.delivered_time > o.promised_time) / COUNT(*), 1) AS late_pct
FROM source.orders o JOIN source.zones z USING (zone_id)
WHERE o.status = 'DELIVERED'
GROUP BY z.zone_name ORDER BY late_pct DESC;

-- 7. Injected defects. Clean data: all 0.
-- With defects: delivered_no_time=2000, before_pickup=1000, status_mismatch=500, driver_missing=1000, fee_missing=2000, late_updated=3000
SELECT
  COUNT(*) FILTER (WHERE status = 'DELIVERED' AND delivered_time IS NULL)          AS delivered_no_time,
  COUNT(*) FILTER (WHERE delivered_time < pickup_time)                             AS before_pickup,
  COUNT(*) FILTER (WHERE status <> 'DELIVERED' AND delivered_time IS NOT NULL)     AS status_mismatch,
  COUNT(*) FILTER (WHERE driver_id IS NULL AND status NOT IN ('CREATED','CANCELLED')) AS driver_missing,
  COUNT(*) FILTER (WHERE delivery_fee IS NULL)                                     AS fee_missing,
  COUNT(*) FILTER (WHERE status = 'DELIVERED' AND updated_at - delivered_time > interval '1 day') AS late_updated
FROM source.orders;

-- 8. Duplicate customers: 200 phone numbers shared by two ids (clean data: 0)
SELECT COUNT(*) AS duplicate_phone_groups FROM (
    SELECT phone FROM source.customers GROUP BY phone HAVING COUNT(*) > 1
) t;

-- 9. NULLs by status, to tell legitimate NULLs from defects
SELECT status,
       COUNT(*) FILTER (WHERE pickup_time IS NULL)    AS null_pickup,
       COUNT(*) FILTER (WHERE driver_id IS NULL)      AS null_driver,
       COUNT(*) FILTER (WHERE delivered_time IS NULL) AS null_delivered
FROM source.orders GROUP BY status ORDER BY status;

-- 10. Checksum: identical across runs with the same seed and settings
SELECT md5(string_agg(
    order_id::text || '|' || status || '|' || COALESCE(delivered_time::text, 'NULL')
    || '|' || COALESCE(driver_id::text, 'NULL') || '|' || items_ordered || '|' || dropoff_lat,
    ',' ORDER BY order_id)) AS checksum
FROM source.orders;

-- 11. In-full rate: about 96%. Trip distance: between 0.5 and 8 km
SELECT ROUND(100.0 * COUNT(*) FILTER (WHERE items_delivered = items_ordered)
             / COUNT(*) FILTER (WHERE status = 'DELIVERED'), 2) AS in_full_pct,
       ROUND(MIN(km)::numeric, 2) AS min_km,
       ROUND(AVG(km)::numeric, 2) AS avg_km,
       ROUND(MAX(km)::numeric, 2) AS max_km
FROM (
    SELECT *, 2 * 6371 * asin(sqrt(
        power(sin(radians(dropoff_lat - pickup_lat) / 2), 2)
        + cos(radians(pickup_lat)) * cos(radians(dropoff_lat))
        * power(sin(radians(dropoff_lon - pickup_lon) / 2), 2))) AS km
    FROM source.orders
) t;
