"""Helpers shared by the ingestion scripts."""
import logging
from datetime import datetime, timezone
from uuid import uuid4

from psycopg2.extras import execute_values


def setup_logging():
    logging.basicConfig(level=logging.INFO, format="%(asctime)s [%(levelname)s] %(message)s")


def new_batch_id():
    """Return a unique id that sorts by start time, e.g. 20261220T031242Z_edcdb46b."""
    return f"{datetime.now(timezone.utc):%Y%m%dT%H%M%SZ}_{uuid4().hex[:8]}"


def upsert(conn, table, key, columns, rows, batch_id):
    """Insert rows into a raw table, replacing rows with the same key. Return the row count.

    rows must have the order of columns; key lists the primary key columns.
    """
    if not rows:
        return 0

    updates = ", ".join(f"{col} = EXCLUDED.{col}" for col in columns if col not in key)
    with conn.cursor() as cur:
        execute_values(
            cur,
            f"""
            INSERT INTO {table} ({', '.join(columns)}, _batch_id) VALUES %s
            ON CONFLICT ({', '.join(key)}) DO UPDATE SET
                {updates}, _ingested_at = now(), _batch_id = EXCLUDED._batch_id
            """,
            [(*row, batch_id) for row in rows],
            page_size=5000,
        )
    return len(rows)
