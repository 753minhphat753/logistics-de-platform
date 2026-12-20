-- raw -> staging

TRUNCATE staging.orders, staging.weather, staging.driver_schedule;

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

-- Files differ in column names and in date format (both were validated on loading).
-- If a day was exported more than once, the file loaded last counts.
WITH named AS (
    SELECT file_id,
           COALESCE(payload ->> 'driver_id',     payload ->> 'DriverID')::int AS driver_id,
           COALESCE(payload ->> 'shift_date',    payload ->> 'Date')  AS shift_date,
           COALESCE(payload ->> 'shift_start',   payload ->> 'Start')::time AS start_time,
           COALESCE(payload ->> 'shift_end',     payload ->> 'End')::time   AS end_time,
           COALESCE(payload ->> 'assigned_zone', payload ->> 'Zone')  AS zone_name
    FROM raw.driver_schedule
), typed AS (
    SELECT file_id, driver_id, start_time, end_time, zone_name,
           to_date(shift_date, CASE WHEN shift_date LIKE '__/__/____' THEN 'DD/MM/YYYY' ELSE 'YYYY-MM-DD' END) AS shift_date
    FROM named
), latest AS (
    SELECT *, MAX(file_id) OVER (PARTITION BY shift_date) AS latest_file_id
    FROM typed
), distinct_rows AS (
    SELECT DISTINCT driver_id, shift_date, start_time, end_time, zone_name
    FROM latest
    WHERE file_id = latest_file_id
)
INSERT INTO staging.driver_schedule
SELECT s.driver_id, s.shift_date,
       (s.shift_date + s.start_time) AT TIME ZONE 'Asia/Ho_Chi_Minh',
       (s.shift_date + s.end_time)   AT TIME ZONE 'Asia/Ho_Chi_Minh',
       s.zone_name, z.zone_id,
       COUNT(*) OVER (PARTITION BY s.driver_id, s.shift_date, s.start_time)
FROM distinct_rows s
LEFT JOIN raw.zones z USING (zone_name);

ANALYZE staging.driver_schedule;

-- Only for days that have a schedule; otherwise nothing can be said.
UPDATE staging.orders o
SET quality_issues = array_append(quality_issues, 'DRIVER_NOT_SCHEDULED')
WHERE driver_id IS NOT NULL
  AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::date IN (SELECT shift_date FROM staging.driver_schedule)
  AND NOT EXISTS (
      SELECT 1 FROM staging.driver_schedule s
      WHERE s.driver_id = o.driver_id
        AND s.shift_date = (o.created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::date
        AND o.created_at >= s.shift_start AND o.created_at < s.shift_end);

ANALYZE staging.orders;
ANALYZE staging.weather;
