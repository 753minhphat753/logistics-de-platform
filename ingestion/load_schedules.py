"""Load driver schedule CSV files into the raw layer.

    python ingestion/load_schedules.py                  # files in data/schedules
    python ingestion/load_schedules.py --dir some/path

Files are recognised by content, so a file that was already seen is skipped even
under another name. A file that cannot be trusted is quarantined as a whole: it is
registered with the reason and none of its rows are loaded. A corrected file has
different content and is picked up by the next run.
"""
import argparse
import csv
import hashlib
import io
import logging
import sys
import time
from collections import Counter
from datetime import datetime
from pathlib import Path

from psycopg2.extras import Json, execute_values

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from config.db import get_connection  # noqa: E402
from ingestion.common import new_batch_id, setup_logging  # noqa: E402

log = logging.getLogger("load_schedules")

# Column names seen in exports. The order of meaning is the same in every layout:
# driver id, name, hire date, shift date, shift start, shift end, zone.
LAYOUTS = (
    ("driver_id", "driver_name", "hire_date", "shift_date", "shift_start", "shift_end", "assigned_zone"),
    ("DriverID", "Name", "HireDate", "Date", "Start", "End", "Zone"),
)
DATE_FORMATS = ("%Y-%m-%d", "%d/%m/%Y")
TIME_FORMATS = ("%H:%M", "%I:%M %p")


class BadFile(Exception):
    """The file cannot be trusted and must be quarantined."""


def check_format(value, formats, line_number):
    for fmt in formats:
        try:
            datetime.strptime(value, fmt)
            return
        except ValueError:
            pass
    raise BadFile(f"line {line_number}: unknown date or time format {value!r}")


def parse(content):
    """Return [(line number, {column: value})]. Raise BadFile if anything is unexpected."""
    try:
        lines = list(csv.reader(io.StringIO(content.decode("utf-8-sig"))))
    except (UnicodeDecodeError, csv.Error) as e:
        raise BadFile(f"not a readable UTF-8 CSV file: {e}") from e
    if len(lines) < 2:
        raise BadFile("file has no data rows")

    header = tuple(lines[0])
    if header not in LAYOUTS:
        raise BadFile(f"unknown columns: {', '.join(header)}")

    rows = []
    for line_number, values in enumerate(lines[1:], start=2):
        if len(values) != len(header) or not all(values):
            raise BadFile(f"line {line_number}: incomplete row")
        driver_id, _, _, shift_date, shift_start, shift_end, _ = values
        if not driver_id.isdigit():
            raise BadFile(f"line {line_number}: invalid driver id {driver_id!r}")
        check_format(shift_date, DATE_FORMATS, line_number)
        check_format(shift_start, TIME_FORMATS, line_number)
        check_format(shift_end, TIME_FORMATS, line_number)
        rows.append((line_number, dict(zip(header, values))))
    return rows


def load_file(conn, path, batch_id):
    """Register one file and load its rows. Return its outcome and the number of rows."""
    content = path.read_bytes()
    checksum = hashlib.sha256(content).hexdigest()

    with conn, conn.cursor() as cur:
        cur.execute("SELECT 1 FROM raw.schedule_files WHERE checksum = %s", (checksum,))
        if cur.fetchone():
            return "skipped", 0

        try:
            rows, status, reason = parse(content), "LOADED", None
        except BadFile as e:
            rows, status, reason = [], "QUARANTINED", str(e)
            log.warning("Quarantined %s: %s", path.name, reason)

        cur.execute(
            """
            INSERT INTO raw.schedule_files (file_name, checksum, status, reason, _batch_id)
            VALUES (%s, %s, %s, %s, %s) RETURNING file_id
            """,
            (path.name, checksum, status, reason, batch_id),
        )
        file_id = cur.fetchone()[0]
        if rows:
            execute_values(
                cur,
                "INSERT INTO raw.driver_schedule (file_id, line_number, payload) VALUES %s",
                [(file_id, line_number, Json(row)) for line_number, row in rows],
            )
    return status.lower(), len(rows)


def main():
    setup_logging()
    parser = argparse.ArgumentParser(description="Load driver schedule files into raw")
    parser.add_argument("--dir", type=Path, default=ROOT / "data" / "schedules")
    args = parser.parse_args()
    started = time.monotonic()
    batch_id = new_batch_id()

    paths = sorted(args.dir.glob("*.csv"))
    if not paths:
        sys.exit(f"No CSV files in {args.dir}")

    outcomes, written = Counter(), 0
    conn = get_connection()
    try:
        # One transaction per file: a failure does not undo the files before it.
        for path in paths:
            outcome, n_rows = load_file(conn, path, batch_id)
            outcomes[outcome] += 1
            written += n_rows
    finally:
        conn.close()

    log.info(
        "batch_id=%s files=%d loaded=%d skipped=%d quarantined=%d written=%d duration=%.2fs",
        batch_id, len(paths), outcomes["loaded"], outcomes["skipped"], outcomes["quarantined"],
        written, time.monotonic() - started,
    )


if __name__ == "__main__":
    main()
