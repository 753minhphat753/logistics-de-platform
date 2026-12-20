-- Star schema. Grain of fact_delivery: one row per completed delivery.
-- Rebuilt from staging on every run. Key -1 is the "unknown" member.

CREATE TABLE IF NOT EXISTS warehouse.dim_zone (
    zone_id       INT PRIMARY KEY,
    zone_name     TEXT NOT NULL,
    city          TEXT NOT NULL,
    area_km2      NUMERIC(8,2),
    centroid_lat  NUMERIC(9,6),
    centroid_lon  NUMERIC(9,6)
);

-- Current state only; history (SCD Type 2) follows in V4.
CREATE TABLE IF NOT EXISTS warehouse.dim_driver (
    driver_id        INT PRIMARY KEY,
    driver_name      TEXT NOT NULL,
    hire_date        DATE,
    current_zone_id  INT REFERENCES warehouse.dim_zone(zone_id),
    is_active        BOOLEAN
);

-- One row per hour, in Vietnam local time
CREATE TABLE IF NOT EXISTS warehouse.dim_time (
    time_key     INT PRIMARY KEY,  -- YYYYMMDDHH
    date         DATE NOT NULL,
    hour         INT NOT NULL,
    hour_bucket  TEXT NOT NULL,
    day_of_week  INT NOT NULL,     -- ISO: 1 = Monday
    day_name     TEXT NOT NULL,
    is_weekend   BOOLEAN NOT NULL,
    is_holiday   BOOLEAN NOT NULL, -- fixed-date public holidays; lunar ones are not included
    week_start   DATE NOT NULL,
    month_start  DATE NOT NULL
);

-- One row per zone and hour
CREATE TABLE IF NOT EXISTS warehouse.dim_weather (
    weather_key       INT PRIMARY KEY,
    zone_id           INT REFERENCES warehouse.dim_zone(zone_id),
    hour_start        TIMESTAMPTZ,
    condition         TEXT NOT NULL,
    temperature_c     NUMERIC(4,1),
    precipitation_mm  NUMERIC(6,2),
    is_bad_weather    BOOLEAN,
    UNIQUE (zone_id, hour_start)
);

CREATE TABLE IF NOT EXISTS warehouse.fact_delivery (
    order_id          BIGINT PRIMARY KEY,
    driver_id         INT NOT NULL REFERENCES warehouse.dim_driver(driver_id),
    zone_id           INT NOT NULL REFERENCES warehouse.dim_zone(zone_id),
    time_key          INT NOT NULL REFERENCES warehouse.dim_time(time_key),  -- hour of delivery
    weather_key       INT NOT NULL REFERENCES warehouse.dim_weather(weather_key),
    promised_time     TIMESTAMPTZ NOT NULL,
    delivered_time    TIMESTAMPTZ NOT NULL,
    distance_km       NUMERIC(8,3) NOT NULL,
    promised_minutes  NUMERIC(8,2) NOT NULL,
    actual_minutes    NUMERIC(8,2) NOT NULL,
    delay_minutes     NUMERIC(8,2) NOT NULL,  -- 0 when not late
    is_on_time        BOOLEAN NOT NULL,
    is_otif           BOOLEAN NOT NULL,
    delivery_cost     NUMERIC(12,2) NOT NULL  -- VND, simulated
);

CREATE INDEX IF NOT EXISTS idx_fact_delivery_time_zone ON warehouse.fact_delivery(time_key, zone_id);
CREATE INDEX IF NOT EXISTS idx_fact_delivery_driver ON warehouse.fact_delivery(driver_id);
