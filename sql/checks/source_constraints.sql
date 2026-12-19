-- Verifies the constraints and trigger on the source tables.
-- Runs in one transaction and rolls back, so existing data is left untouched.

\set ON_ERROR_STOP on
BEGIN;

-- Negative ids cannot collide with generated data.
INSERT INTO source.zones (zone_id, zone_name, city, area_km2, centroid_lat, centroid_lon)
VALUES (-1, 'Test Zone', 'HCMC', 10.5, 10.77, 106.70);
INSERT INTO source.customers (customer_id, customer_name) VALUES (-1, 'Test Customer');
INSERT INTO source.drivers (driver_id, driver_name, hire_date, current_zone_id)
VALUES (-1, 'Test Driver', '2025-01-01', -1);

DO $$
DECLARE
    insert_sql CONSTANT TEXT :=
        'INSERT INTO source.orders (order_id, customer_id, driver_id, zone_id, promised_time, status,
                                    items_ordered, pickup_lat, pickup_lon, dropoff_lat, dropoff_lon,
                                    delivery_fee, updated_at)
         VALUES (-1, $1, -1, -1, ''2026-07-01 11:00'', $2, $3, 10.77, 106.70, 10.78, 106.71, $4,
                 ''2026-07-01 10:00'')';
    local_now CONSTANT TIMESTAMP := now() AT TIME ZONE 'Asia/Ho_Chi_Minh';
    actual TIMESTAMP;
BEGIN
    BEGIN
        EXECUTE insert_sql USING -1, 'WRONG_STATUS', 1, 25000;
        RAISE EXCEPTION 'FAIL: invalid status accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: invalid status rejected';
    END;

    BEGIN
        EXECUTE insert_sql USING -99, 'CREATED', 1, 25000;
        RAISE EXCEPTION 'FAIL: unknown customer accepted';
    EXCEPTION WHEN foreign_key_violation THEN RAISE NOTICE 'PASS: unknown customer rejected';
    END;

    BEGIN
        EXECUTE insert_sql USING -1, 'CREATED', 0, 25000;
        RAISE EXCEPTION 'FAIL: zero items_ordered accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: zero items_ordered rejected';
    END;

    BEGIN
        EXECUTE insert_sql USING -1, 'CREATED', 1, -5;
        RAISE EXCEPTION 'FAIL: negative delivery_fee accepted';
    EXCEPTION WHEN check_violation THEN RAISE NOTICE 'PASS: negative delivery_fee rejected';
    END;

    EXECUTE insert_sql USING -1, 'CREATED', 1, 25000;
    RAISE NOTICE 'PASS: valid order accepted';

    UPDATE source.orders SET status = 'IN_TRANSIT' WHERE order_id = -1 RETURNING updated_at INTO actual;
    IF actual IS DISTINCT FROM local_now THEN
        RAISE EXCEPTION 'FAIL: updated_at is %, expected %', actual, local_now;
    END IF;
    RAISE NOTICE 'PASS: trigger sets updated_at to Vietnam local time';
END $$;

ROLLBACK;
