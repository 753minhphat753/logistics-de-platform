-- Simulated operational (OLTP) database.
-- All timestamps are naive Vietnam local time (UTC+7). The server clock may run
-- in UTC, so "now" is always converted explicitly.

CREATE TABLE IF NOT EXISTS source.zones (
    zone_id       SERIAL PRIMARY KEY,
    zone_name     TEXT NOT NULL UNIQUE,
    city          TEXT NOT NULL,
    area_km2      NUMERIC(8,2) CHECK (area_km2 > 0),
    centroid_lat  NUMERIC(9,6) NOT NULL,  -- used to query the weather API (V2)
    centroid_lon  NUMERIC(9,6) NOT NULL
);

CREATE TABLE IF NOT EXISTS source.customers (
    customer_id    SERIAL PRIMARY KEY,
    customer_name  TEXT NOT NULL,
    phone          TEXT,
    created_at     TIMESTAMP NOT NULL DEFAULT (now() AT TIME ZONE 'Asia/Ho_Chi_Minh')
);

CREATE TABLE IF NOT EXISTS source.drivers (
    driver_id        SERIAL PRIMARY KEY,
    driver_name      TEXT NOT NULL,
    hire_date        DATE NOT NULL,
    current_zone_id  INT REFERENCES source.zones(zone_id),
    is_active        BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE IF NOT EXISTS source.orders (
    order_id         BIGSERIAL PRIMARY KEY,
    customer_id      INT NOT NULL REFERENCES source.customers(customer_id),
    driver_id        INT REFERENCES source.drivers(driver_id),
    zone_id          INT NOT NULL REFERENCES source.zones(zone_id),  -- drop-off zone
    pickup_time      TIMESTAMP,
    promised_time    TIMESTAMP NOT NULL,
    delivered_time   TIMESTAMP,
    status           TEXT NOT NULL
        CHECK (status IN ('CREATED','ASSIGNED','PICKED_UP','IN_TRANSIT',
                          'DELIVERED','FAILED','CANCELLED')),
    items_ordered    INT NOT NULL CHECK (items_ordered > 0),
    items_delivered  INT CHECK (items_delivered >= 0),  -- NULL until delivered
    pickup_lat       NUMERIC(9,6) NOT NULL,
    pickup_lon       NUMERIC(9,6) NOT NULL,
    dropoff_lat      NUMERIC(9,6) NOT NULL,
    dropoff_lon      NUMERIC(9,6) NOT NULL,
    delivery_fee     NUMERIC(10,2) CHECK (delivery_fee >= 0),  -- VND charged to the customer
    created_at       TIMESTAMP NOT NULL DEFAULT (now() AT TIME ZONE 'Asia/Ho_Chi_Minh'),
    updated_at       TIMESTAMP NOT NULL DEFAULT (now() AT TIME ZONE 'Asia/Ho_Chi_Minh')
);

-- Supports incremental loads filtered on updated_at
CREATE INDEX IF NOT EXISTS idx_orders_updated_at ON source.orders(updated_at);

-- PostgreSQL does not index foreign keys automatically
CREATE INDEX IF NOT EXISTS idx_orders_driver_id   ON source.orders(driver_id);
CREATE INDEX IF NOT EXISTS idx_orders_zone_id     ON source.orders(zone_id);
CREATE INDEX IF NOT EXISTS idx_orders_customer_id ON source.orders(customer_id);

-- Keep updated_at current on every UPDATE
CREATE OR REPLACE FUNCTION source.set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = now() AT TIME ZONE 'Asia/Ho_Chi_Minh';
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_orders_updated_at ON source.orders;
CREATE TRIGGER trg_orders_updated_at
BEFORE UPDATE ON source.orders
FOR EACH ROW EXECUTE FUNCTION source.set_updated_at();
