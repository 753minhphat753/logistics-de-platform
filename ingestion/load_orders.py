"""Incremental ingestion from source.orders to raw.orders.

    python ingestion/load_orders.py
"""
import logging
import sys
import time
from datetime import timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from config.db import get_connection  # noqa: E402
from ingestion.common import new_batch_id, setup_logging, upsert  # noqa: E402

log = logging.getLogger("load_orders")

# Look back slightly before the watermark so transactions that started before
# the previous run and committed afterwards are not skipped.
OVERLAP = timedelta(minutes=15)

COLUMNS = (
    "order_id",
    "customer_id",
    "driver_id",
    "zone_id",
    "pickup_time",
    "promised_time",
    "delivered_time",
    "status",
    "items_ordered",
    "items_delivered",
    "pickup_lat",
    "pickup_lon",
    "dropoff_lat",
    "dropoff_lon",
    "delivery_fee",
    "created_at",
    "updated_at",
)


def get_watermark(conn):
    """Return the latest updated_at already present in raw.orders, or None."""
    with conn.cursor() as cur:
        cur.execute("SELECT MAX(updated_at) FROM raw.orders")
        return cur.fetchone()[0]


def extract(conn, watermark):
    """Read orders from source.orders, full load when watermark is None."""
    cols_sql = ", ".join(COLUMNS)
    with conn.cursor() as cur:
        if watermark is None:
            cur.execute(
                f"SELECT {cols_sql} FROM source.orders ORDER BY updated_at, order_id"
            )
        else:
            since = watermark - OVERLAP
            cur.execute(
                f"SELECT {cols_sql} FROM source.orders "
                "WHERE updated_at >= %s ORDER BY updated_at, order_id",
                (since,),
            )
        return cur.fetchall()


def main():
    setup_logging()
    start = time.monotonic()
    batch_id = new_batch_id()

    conn = get_connection()
    try:
        with conn:
            watermark = get_watermark(conn)
            rows = extract(conn, watermark)
            written = upsert(conn, "raw.orders", ["order_id"], COLUMNS, rows, batch_id)
        duration = time.monotonic() - start
        log.info(
            "batch_id=%s watermark=%s read=%d written=%d duration=%.2fs",
            batch_id,
            watermark,
            len(rows),
            written,
            duration,
        )
    finally:
        conn.close()


if __name__ == "__main__":
    main()
