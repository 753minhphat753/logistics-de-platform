-- Reconciles the warehouse with the raw layer. Read-only.

-- 1. KPIs recomputed directly from raw must equal the warehouse: both rows identical.
SELECT 'raw' AS computed_from,
       COUNT(*) AS deliveries,
       COUNT(*) FILTER (WHERE delivered_time <= promised_time) AS on_time,
       COUNT(*) FILTER (WHERE delivered_time <= promised_time AND items_delivered = items_ordered) AS otif,
       ROUND(AVG(EXTRACT(EPOCH FROM delivered_time - promised_time) / 60)
             FILTER (WHERE delivered_time > promised_time), 2) AS avg_delay
FROM raw.orders
WHERE status = 'DELIVERED' AND delivered_time >= pickup_time
UNION ALL
SELECT 'warehouse', COUNT(*), COUNT(*) FILTER (WHERE is_on_time), COUNT(*) FILTER (WHERE is_otif),
       ROUND(AVG(delay_minutes) FILTER (WHERE NOT is_on_time), 2)
FROM warehouse.fact_delivery;

-- 2. Every column must be 0.
SELECT (SELECT COUNT(*) FROM raw.orders) - (SELECT COUNT(*) FROM staging.orders) AS orders_lost_in_staging,
       (SELECT COUNT(*) FROM warehouse.fact_delivery WHERE weather_key = -1) AS without_weather,
       (SELECT COUNT(*) FROM warehouse.fact_delivery WHERE driver_id = -1)
         - (SELECT COUNT(*) FROM staging.orders WHERE quality_issues = ARRAY['DRIVER_MISSING']) AS unexplained_unknown_driver,
       (SELECT COUNT(*) FROM warehouse.fact_delivery WHERE actual_minutes < 0 OR distance_km <= 0) AS impossible_measures,
       (SELECT COUNT(*) FROM warehouse.fact_delivery) - (SELECT SUM(deliveries) FROM warehouse.v_zone_daily) AS lost_in_views;

-- 3. Quality issues found in staging; compare with docs/injected_defects.md
SELECT issue, COUNT(*) AS orders
FROM staging.orders, unnest(quality_issues) AS issue
GROUP BY issue ORDER BY issue;
