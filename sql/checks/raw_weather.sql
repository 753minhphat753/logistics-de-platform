-- Checks the coverage of raw.weather. Read-only.

-- 1. One row per zone. missing_days, incomplete_days and null_values must be 0.
SELECT z.zone_id, z.zone_name,
       MIN(w.weather_date) AS first_day,
       MAX(w.weather_date) AS last_day,
       MAX(w.weather_date) - MIN(w.weather_date) + 1 - COUNT(w.weather_date) AS missing_days,
       COUNT(*) FILTER (WHERE jsonb_array_length(w.payload #> '{hourly,time}') <> 24) AS incomplete_days,
       SUM(jsonb_array_length(jsonb_path_query_array(w.payload, '$.hourly.*[*] ? (@ == null)'))) AS null_values
FROM source.zones z
LEFT JOIN raw.weather w USING (zone_id)
GROUP BY z.zone_id ORDER BY z.zone_id;

-- 2. Delivered orders without weather for their zone and UTC day: must be 0.
--    Skips the injected DELIVERED_BEFORE_PICKUP rows, whose delivered_time is wrong.
SELECT COUNT(*) AS deliveries_without_weather
FROM raw.orders o
WHERE o.delivered_time IS NOT NULL
  AND (o.delivered_time < o.pickup_time) IS NOT TRUE
  AND NOT EXISTS (
      SELECT 1 FROM raw.weather w
      WHERE w.zone_id = o.zone_id
        AND w.weather_date = (o.delivered_time - interval '7 hours')::date);

-- 3. Rain by local hour of day (average mm, all zones)
SELECT EXTRACT(HOUR FROM t.hour_utc::timestamp + interval '7 hours') AS local_hour,
       ROUND(AVG(p.mm::numeric), 2) AS avg_precipitation_mm
FROM raw.weather w
CROSS JOIN LATERAL jsonb_array_elements_text(w.payload #> '{hourly,time}') WITH ORDINALITY AS t(hour_utc, i)
JOIN LATERAL jsonb_array_elements_text(w.payload #> '{hourly,precipitation}') WITH ORDINALITY AS p(mm, i) USING (i)
GROUP BY local_hour ORDER BY local_hour;
