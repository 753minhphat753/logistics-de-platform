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
