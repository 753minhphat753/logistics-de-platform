-- Cleaned data: typed, in UTC, one row per business key. Rebuilt on every run.
-- TIMESTAMPTZ stores an absolute point in time (UTC internally).

CREATE TABLE IF NOT EXISTS staging.orders (
    order_id         BIGINT PRIMARY KEY,
    customer_id      INT,
    driver_id        INT,
    zone_id          INT,
    pickup_time      TIMESTAMPTZ,
    promised_time    TIMESTAMPTZ,
    delivered_time   TIMESTAMPTZ,
    status           TEXT,
    items_ordered    INT,
    items_delivered  INT,
    pickup_lat       NUMERIC(9,6),
    pickup_lon       NUMERIC(9,6),
    dropoff_lat      NUMERIC(9,6),
    dropoff_lon      NUMERIC(9,6),
    delivery_fee     NUMERIC(10,2),
    created_at       TIMESTAMPTZ,
    updated_at       TIMESTAMPTZ,
    quality_issues   TEXT[] NOT NULL  -- names from docs/injected_defects.md; empty = valid
);

-- One row per zone and hour. All values describe the hour that begins at hour_start.
CREATE TABLE IF NOT EXISTS staging.weather (
    zone_id           INT NOT NULL,
    hour_start        TIMESTAMPTZ NOT NULL,
    temperature_c     NUMERIC(4,1),
    precipitation_mm  NUMERIC(6,2),
    weather_code      INT,  -- WMO code
    PRIMARY KEY (zone_id, hour_start)
);

-- One row per driver, shift and zone
CREATE TABLE IF NOT EXISTS staging.driver_schedule (
    driver_id       INT NOT NULL,
    shift_date      DATE NOT NULL,  -- Vietnam local date
    shift_start     TIMESTAMPTZ NOT NULL,
    shift_end       TIMESTAMPTZ NOT NULL,
    zone_name       TEXT NOT NULL,
    zone_id         INT,            -- NULL if the zone name is unknown
    zones_in_shift  INT NOT NULL,   -- more than 1: the file puts the driver in several zones at once
    PRIMARY KEY (driver_id, shift_start, zone_name)
);
