-- Raw layer schema: raw landing table for order data
-- Convention: raw tables accept dirty/missing data without foreign keys or business checks
-- Timestamps are local Vietnam time (UTC+7) matching source system convention

CREATE SCHEMA IF NOT EXISTS raw;

CREATE TABLE IF NOT EXISTS raw.orders (
    -- Business columns matching source.orders
    -- All business columns are nullable to accept incomplete/dirty records
    order_id         BIGINT PRIMARY KEY,
    customer_id      INT,
    driver_id        INT,
    zone_id          INT,
    pickup_time      TIMESTAMP,
    promised_time    TIMESTAMP,
    delivered_time   TIMESTAMP,
    status           TEXT,
    delivery_fee     NUMERIC(10,2),
    created_at       TIMESTAMP,
    updated_at       TIMESTAMP,

    -- Metadata audit columns for lineage and tracking
    _ingested_at     TIMESTAMP NOT NULL DEFAULT now(),
    _batch_id        TEXT,
    _source_system   TEXT NOT NULL DEFAULT 'orders_db'
);

-- Index on updated_at to accelerate watermark queries and incremental processing
CREATE INDEX IF NOT EXISTS idx_raw_orders_updated_at ON raw.orders(updated_at);

-- Index on _batch_id to support batch-level auditing and rollback operations
CREATE INDEX IF NOT EXISTS idx_raw_orders_batch_id ON raw.orders(_batch_id);
