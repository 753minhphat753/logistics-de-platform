"""Load zones and drivers from the order database into the raw layer.

    python ingestion/load_reference.py

Both tables are small and have no updated_at, so every run reads them in full.
Rows deleted in the source stay in raw, because old orders still refer to them.
"""
import logging
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from config.db import get_connection  # noqa: E402
from ingestion.common import new_batch_id, setup_logging, upsert  # noqa: E402

log = logging.getLogger("load_reference")

# table name -> columns, primary key first
TABLES = {
    "zones": ("zone_id", "zone_name", "city", "area_km2", "centroid_lat", "centroid_lon"),
    "drivers": ("driver_id", "driver_name", "hire_date", "current_zone_id", "is_active"),
}


def load_table(conn, table, columns, batch_id):
    with conn.cursor() as cur:
        cur.execute(f"SELECT {', '.join(columns)} FROM source.{table}")
        rows = cur.fetchall()
    return upsert(conn, f"raw.{table}", columns[:1], columns, rows, batch_id)


def main():
    setup_logging()
    started = time.monotonic()
    batch_id = new_batch_id()

    conn = get_connection()
    try:
        with conn:
            counts = {table: load_table(conn, table, columns, batch_id) for table, columns in TABLES.items()}
    finally:
        conn.close()

    log.info("batch_id=%s written=%s duration=%.2fs", batch_id, counts, time.monotonic() - started)


if __name__ == "__main__":
    main()
