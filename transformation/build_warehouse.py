"""Rebuild staging and the warehouse from the raw layer.

    python transformation/build_warehouse.py

Everything runs in one transaction: readers see the previous version until the
new one is complete, and a failed run changes nothing.
"""
import logging
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from config.db import get_connection  # noqa: E402
from config.parameters import KPI_PARAMETERS  # noqa: E402

log = logging.getLogger("build_warehouse")

SQL_DIR = Path(__file__).resolve().parent / "sql"

TABLES = (
    "raw.orders",
    "staging.orders",
    "staging.weather",
    "staging.driver_schedule",
    "warehouse.dim_zone",
    "warehouse.dim_driver",
    "warehouse.dim_time",
    "warehouse.dim_weather",
    "warehouse.fact_delivery",
)


def main():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")
    started = time.monotonic()

    conn = get_connection()
    try:
        with conn, conn.cursor() as cur:
            for path in sorted(SQL_DIR.glob("*.sql")):
                step_started = time.monotonic()
                cur.execute(path.read_text(encoding="utf-8"), KPI_PARAMETERS)
                log.info("%s duration=%.2fs", path.name, time.monotonic() - step_started)

            for table in TABLES:
                cur.execute(f"SELECT COUNT(*) FROM {table}")
                log.info("%-25s rows=%d", table, cur.fetchone()[0])
    finally:
        conn.close()

    log.info("Warehouse rebuilt, duration=%.2fs", time.monotonic() - started)


if __name__ == "__main__":
    main()
