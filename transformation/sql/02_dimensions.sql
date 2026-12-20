-- raw/staging -> dimensions

TRUNCATE warehouse.fact_delivery, warehouse.dim_weather, warehouse.dim_time,
         warehouse.dim_driver, warehouse.dim_zone;

INSERT INTO warehouse.dim_zone
SELECT zone_id, zone_name, city, area_km2, centroid_lat, centroid_lon
FROM raw.zones;

INSERT INTO warehouse.dim_driver
SELECT driver_id, driver_name, hire_date, current_zone_id, is_active FROM raw.drivers
UNION ALL
SELECT -1, 'Unknown', NULL, NULL, NULL;

INSERT INTO warehouse.dim_time
SELECT to_char(h, 'YYYYMMDDHH24')::int,
       h::date,
       EXTRACT(HOUR FROM h)::int,
       CASE
           WHEN EXTRACT(HOUR FROM h) < 6  THEN 'Night (00-05)'
           WHEN EXTRACT(HOUR FROM h) < 11 THEN 'Morning (06-10)'
           WHEN EXTRACT(HOUR FROM h) < 13 THEN 'Lunch peak (11-12)'
           WHEN EXTRACT(HOUR FROM h) < 18 THEN 'Afternoon (13-17)'
           WHEN EXTRACT(HOUR FROM h) < 20 THEN 'Evening peak (18-19)'
           ELSE 'Evening (20-23)'
       END,
       EXTRACT(ISODOW FROM h)::int,
       to_char(h, 'FMDay'),
       EXTRACT(ISODOW FROM h) IN (6, 7),
       to_char(h, 'MMDD') IN ('0101', '0430', '0501', '0902'),
       date_trunc('week', h)::date,
       date_trunc('month', h)::date
FROM (
    SELECT MIN(delivered_time) AT TIME ZONE 'Asia/Ho_Chi_Minh' AS first_delivery,
           MAX(delivered_time) AT TIME ZONE 'Asia/Ho_Chi_Minh' AS last_delivery
    FROM staging.orders
) r
CROSS JOIN LATERAL generate_series(
    date_trunc('day', r.first_delivery),
    date_trunc('day', r.last_delivery) + interval '23 hours',
    interval '1 hour') AS h;

INSERT INTO warehouse.dim_weather
SELECT (ROW_NUMBER() OVER (ORDER BY hour_start, zone_id))::int,
       zone_id, hour_start,
       CASE
           WHEN weather_code IN (0, 1) THEN 'Clear'
           WHEN weather_code IN (2, 3) THEN 'Cloudy'
           WHEN weather_code IN (45, 48) THEN 'Fog'
           WHEN weather_code BETWEEN 51 AND 57 THEN 'Drizzle'
           WHEN weather_code BETWEEN 61 AND 67 OR weather_code BETWEEN 80 AND 82 THEN 'Rain'
           WHEN weather_code >= 95 THEN 'Thunderstorm'
           WHEN weather_code IS NULL THEN 'Unknown'
           ELSE 'Other'
       END,
       temperature_c, precipitation_mm,
       precipitation_mm >= %(bad_weather_mm)s
FROM staging.weather
UNION ALL
SELECT -1, NULL, NULL, 'Unknown', NULL, NULL, NULL;

ANALYZE warehouse.dim_weather;
