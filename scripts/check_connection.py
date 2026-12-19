"""Check the PostgreSQL connection and that all layer schemas exist.

    python scripts/check_connection.py
"""
import sys
from pathlib import Path

import psycopg2

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from config.db import get_connection  # noqa: E402

EXPECTED_SCHEMAS = {"source", "raw", "staging", "warehouse"}


def main():
    try:
        conn = get_connection()
    except psycopg2.OperationalError as e:
        sys.exit(f"[ERROR] Cannot connect to PostgreSQL: {e}\nIs the container running? Check `docker ps`.")

    try:
        with conn.cursor() as cur:
            cur.execute("SELECT schema_name FROM information_schema.schemata")
            missing = EXPECTED_SCHEMAS - {row[0] for row in cur.fetchall()}
    finally:
        conn.close()

    if missing:
        sys.exit(f"[ERROR] Connected, but schemas are missing: {sorted(missing)}. Run sql/00_schemas.sql.")
    print(f"[OK] Connected. Schemas present: {sorted(EXPECTED_SCHEMAS)}")


if __name__ == "__main__":
    main()
