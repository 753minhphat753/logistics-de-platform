-- Landing table for orders: same columns as source.orders, but no foreign keys,
-- no CHECKs and nullable columns, so bad records land instead of failing the load.
-- Business timestamps keep the source convention (naive, UTC+7).

CREATE TABLE IF NOT EXISTS raw.orders (
    order_id         BIGINT PRIMARY KEY,  -- upsert key
    customer_id      INT,
    driver_id        INT,
    zone_id          INT,
    pickup_time      TIMESTAMP,
    promised_time    TIMESTAMP,
    delivered_time   TIMESTAMP,
    status           TEXT,
    items_ordered    INT,
    items_delivered  INT,
    pickup_lat       NUMERIC(9,6),
    pickup_lon       NUMERIC(9,6),
    dropoff_lat      NUMERIC(9,6),
    dropoff_lon      NUMERIC(9,6),
    delivery_fee     NUMERIC(10,2),
    created_at       TIMESTAMP,
    updated_at       TIMESTAMP,

    -- Load metadata
    _ingested_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    _batch_id        TEXT NOT NULL,
    _source_system   TEXT NOT NULL DEFAULT 'orders_db'
);

-- Incremental reads into staging
CREATE INDEX IF NOT EXISTS idx_raw_orders_updated_at ON raw.orders(updated_at);

-- Batch-level auditing
CREATE INDEX IF NOT EXISTS idx_raw_orders_batch_id ON raw.orders(_batch_id);

-- Hourly weather as JSON, one row per zone and UTC day. The payload keeps the
-- API's own structure and values; it is unpacked into typed columns in staging.

CREATE TABLE IF NOT EXISTS raw.weather (
    zone_id          INT NOT NULL,
    weather_date     DATE NOT NULL,  -- UTC
    payload          JSONB NOT NULL,

    -- Load metadata
    _ingested_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    _batch_id        TEXT NOT NULL,
    _source_system   TEXT NOT NULL DEFAULT 'open_meteo',

    PRIMARY KEY (zone_id, weather_date)  -- upsert key
);

-- Reference data, loaded in full on every run

CREATE TABLE IF NOT EXISTS raw.zones (
    zone_id          INT PRIMARY KEY,
    zone_name        TEXT,
    city             TEXT,
    area_km2         NUMERIC(8,2),
    centroid_lat     NUMERIC(9,6),
    centroid_lon     NUMERIC(9,6),
    _ingested_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    _batch_id        TEXT NOT NULL,
    _source_system   TEXT NOT NULL DEFAULT 'orders_db'
);

CREATE TABLE IF NOT EXISTS raw.drivers (
    driver_id        INT PRIMARY KEY,
    driver_name      TEXT,
    hire_date        DATE,
    current_zone_id  INT,
    is_active        BOOLEAN,
    _ingested_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    _batch_id        TEXT NOT NULL,
    _source_system   TEXT NOT NULL DEFAULT 'orders_db'
);

-- Driver schedules: every file seen, and the rows of the accepted ones as JSON
-- with the column names of the file. A file is identified by its content.

CREATE TABLE IF NOT EXISTS raw.schedule_files (
    file_id          SERIAL PRIMARY KEY,
    file_name        TEXT NOT NULL,
    checksum         TEXT NOT NULL UNIQUE,  -- SHA-256
    status           TEXT NOT NULL CHECK (status IN ('LOADED', 'QUARANTINED')),
    reason           TEXT,                  -- why it was quarantined
    _ingested_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
    _batch_id        TEXT NOT NULL,
    _source_system   TEXT NOT NULL DEFAULT 'schedule_csv'
);

CREATE TABLE IF NOT EXISTS raw.driver_schedule (
    file_id          INT NOT NULL REFERENCES raw.schedule_files(file_id) ON DELETE CASCADE,
    line_number      INT NOT NULL,
    payload          JSONB NOT NULL,
    PRIMARY KEY (file_id, line_number)
);
