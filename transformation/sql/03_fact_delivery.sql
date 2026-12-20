-- staging + dimensions -> fact_delivery
-- Completed deliveries only. Rows delivered before pickup are left out because
-- their delivery time, and so every time-based measure, is wrong.

WITH completed AS (
    SELECT o.*,
           2 * 6371 * asin(sqrt(
               power(sin(radians(dropoff_lat - pickup_lat) / 2), 2)
               + cos(radians(pickup_lat)) * cos(radians(dropoff_lat))
               * power(sin(radians(dropoff_lon - pickup_lon) / 2), 2))) AS km,
           delivered_time <= promised_time + make_interval(mins => %(grace_minutes)s) AS on_time
    FROM staging.orders o
    WHERE status = 'DELIVERED'
      AND delivered_time IS NOT NULL
      AND NOT quality_issues @> ARRAY['DELIVERED_BEFORE_PICKUP']
)
INSERT INTO warehouse.fact_delivery
SELECT c.order_id,
       COALESCE(d.driver_id, -1),
       c.zone_id,
       to_char(c.delivered_time AT TIME ZONE 'Asia/Ho_Chi_Minh', 'YYYYMMDDHH24')::int,
       COALESCE(w.weather_key, -1),
       c.promised_time,
       c.delivered_time,
       c.km,
       EXTRACT(EPOCH FROM c.promised_time - c.pickup_time) / 60,
       EXTRACT(EPOCH FROM c.delivered_time - c.pickup_time) / 60,
       GREATEST(0, EXTRACT(EPOCH FROM c.delivered_time - c.promised_time) / 60),
       c.on_time,
       c.on_time AND c.items_delivered = c.items_ordered,
       c.km * %(cost_per_km)s + %(base_fee)s
FROM completed c
LEFT JOIN warehouse.dim_driver d ON d.driver_id = c.driver_id
LEFT JOIN warehouse.dim_weather w
       ON w.zone_id = c.zone_id AND w.hour_start = date_trunc('hour', c.delivered_time);

ANALYZE warehouse.fact_delivery;
