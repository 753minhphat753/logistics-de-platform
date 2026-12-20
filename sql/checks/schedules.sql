-- Checks the driver schedules after loading and transforming. Read-only.
-- Compare with "schedule_file_defects" in docs/injected_defects.json.

-- 1. Files that were not accepted
SELECT file_name, reason FROM raw.schedule_files WHERE status = 'QUARANTINED' ORDER BY file_name;

-- 2. Days with orders but no usable schedule: missing and quarantined files
SELECT d::date AS day_without_schedule
FROM (SELECT DISTINCT (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::date AS d FROM staging.orders) o
WHERE d NOT IN (SELECT shift_date FROM staging.driver_schedule)
ORDER BY d;

-- 3. With the default data: 86 files loaded, 6 of them with renamed columns,
--    9 with the other date format, 24 duplicate rows, 10 drivers in two zones
SELECT (SELECT COUNT(*) FROM raw.schedule_files WHERE status = 'LOADED') AS loaded_files,
       COUNT(DISTINCT file_id) FILTER (WHERE payload ? 'DriverID') AS renamed_columns,
       COUNT(DISTINCT file_id) FILTER (WHERE COALESCE(payload ->> 'shift_date', payload ->> 'Date') LIKE '%/%') AS other_date_format,
       COUNT(*) - COUNT(DISTINCT (file_id, payload)) AS duplicate_rows,
       (SELECT COUNT(DISTINCT (driver_id, shift_start)) FROM staging.driver_schedule WHERE zones_in_shift > 1) AS drivers_in_two_zones,
       (SELECT COUNT(*) FROM staging.driver_schedule WHERE zone_id IS NULL) AS unknown_zones
FROM raw.driver_schedule;

-- 4. Every order that is not cancelled, on a day with a schedule, is in v_zone_load: must be 0
SELECT (SELECT COUNT(*) FROM staging.orders
        WHERE status <> 'CANCELLED'
          AND (created_at AT TIME ZONE 'Asia/Ho_Chi_Minh')::date IN (SELECT shift_date FROM staging.driver_schedule))
     - (SELECT SUM(orders) FROM warehouse.v_zone_load) AS orders_missing_in_zone_load;
