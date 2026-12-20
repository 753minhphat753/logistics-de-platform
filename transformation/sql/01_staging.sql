-- raw -> staging

TRUNCATE staging.orders, staging.weather;

-- Source timestamps are naive Vietnam local time.
INSERT INTO staging.orders
SELECT order_id, customer_id, driver_id, zone_id,
       pickup_time    AT TIME ZONE 'Asia/Ho_Chi_Minh',
       promised_time  AT TIME ZONE 'Asia/Ho_Chi_Minh',
       delivered_time AT TIME ZONE 'Asia/Ho_Chi_Minh',
       status, items_ordered, items_delivered,
       pickup_lat, pickup_lon, dropoff_lat, dropoff_lon, delivery_fee,
       created_at     AT TIME ZONE 'Asia/Ho_Chi_Minh',
       updated_at     AT TIME ZONE 'Asia/Ho_Chi_Minh',
       array_remove(ARRAY[
           CASE WHEN status = 'DELIVERED' AND delivered_time IS NULL THEN 'DELIVERED_NO_TIME' END,
           CASE WHEN delivered_time < pickup_time THEN 'DELIVERED_BEFORE_PICKUP' END,
           CASE WHEN status <> 'DELIVERED' AND delivered_time IS NOT NULL THEN 'STATUS_TIME_MISMATCH' END,
           CASE WHEN driver_id IS NULL AND status NOT IN ('CREATED', 'CANCELLED') THEN 'DRIVER_MISSING' END,
           CASE WHEN delivery_fee IS NULL THEN 'FEE_MISSING' END
       ], NULL)
FROM raw.orders;

-- Open-Meteo labels temperature with the instant, but precipitation and weather
-- code with the END of the hour they cover. Reading those two from the next label
-- makes every column describe the hour that begins at hour_start.
WITH hourly AS MATERIALIZED (
    SELECT w.zone_id,
           (h.time || 'Z')::timestamptz AS label,
           h.temperature::numeric AS temperature_c,
           h.precipitation::numeric AS precipitation_mm,
           h.code::int AS weather_code
    FROM raw.weather w
    CROSS JOIN LATERAL ROWS FROM (
        jsonb_array_elements_text(w.payload #> '{hourly,time}'),
        jsonb_array_elements_text(w.payload #> '{hourly,temperature_2m}'),
        jsonb_array_elements_text(w.payload #> '{hourly,precipitation}'),
        jsonb_array_elements_text(w.payload #> '{hourly,weather_code}')
    ) AS h(time, temperature, precipitation, code)
)
INSERT INTO staging.weather
SELECT cur.zone_id, cur.label, cur.temperature_c, nxt.precipitation_mm, nxt.weather_code
FROM hourly cur
JOIN hourly nxt ON nxt.zone_id = cur.zone_id AND nxt.label = cur.label + interval '1 hour';

ANALYZE staging.orders;
ANALYZE staging.weather;
