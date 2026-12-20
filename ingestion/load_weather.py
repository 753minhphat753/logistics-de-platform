"""Load hourly weather for every zone from Open-Meteo into raw.weather.

    python ingestion/load_weather.py                                         # new and recent days
    python ingestion/load_weather.py --start 2026-07-01 --end 2026-07-31     # reload a period

Weather data by Open-Meteo.com (CC BY 4.0).
"""
import argparse
import logging
import sys
import time
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import requests
from psycopg2.extras import Json
from requests.adapters import HTTPAdapter
from urllib3.util.retry import Retry

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from config.db import get_connection  # noqa: E402
from ingestion.common import new_batch_id, setup_logging, upsert  # noqa: E402

log = logging.getLogger("load_weather")

API_URL = "https://archive-api.open-meteo.com/v1/archive"
HOURLY_VARIABLES = ("temperature_2m", "precipitation", "weather_code")

# Open-Meteo replaces preliminary values with reanalysis about 5 days later,
# so recent days are loaded again.
LOOKBACK = timedelta(days=7)


def get_zones(conn):
    """Return (zone_id, lat, lon, last loaded date or None) for every zone."""
    with conn.cursor() as cur:
        cur.execute(
            """
            SELECT z.zone_id, z.centroid_lat, z.centroid_lon, MAX(w.weather_date)
            FROM source.zones z
            LEFT JOIN raw.weather w USING (zone_id)
            GROUP BY z.zone_id
            ORDER BY z.zone_id
            """
        )
        return cur.fetchall()


def get_first_order_date(conn):
    """Return the UTC date of the first order (source timestamps are UTC+7)."""
    with conn.cursor() as cur:
        cur.execute("SELECT (MIN(created_at) - interval '7 hours')::date FROM source.orders")
        return cur.fetchone()[0]


def choose_start(zones, first_order_date):
    """Continue from the zone that is furthest behind; a new zone needs the full history."""
    last_dates = [last_date for *_, last_date in zones]
    if None in last_dates:
        return first_order_date
    return min(last_dates) - LOOKBACK


def fetch(zones, start, end):
    """Request all zones in one call and return one response object per zone."""
    session = requests.Session()
    retry = Retry(total=3, backoff_factor=2, status_forcelist=(429, 500, 502, 503, 504))
    session.mount("https://", HTTPAdapter(max_retries=retry))
    response = session.get(
        API_URL,
        params={
            "latitude": ",".join(str(lat) for _, lat, _, _ in zones),
            "longitude": ",".join(str(lon) for _, _, lon, _ in zones),
            "start_date": start.isoformat(),
            "end_date": end.isoformat(),
            "hourly": ",".join(HOURLY_VARIABLES),
            "timezone": "UTC",
        },
        timeout=60,
    )
    if not response.ok:
        raise RuntimeError(f"Open-Meteo returned HTTP {response.status_code}: {response.text[:300]}")
    body = response.json()
    # A single location is returned as an object instead of a list.
    return body if isinstance(body, list) else [body]


def split_by_day(location, start, end):
    """Yield (date, payload) per day. Raise if the hours are not exactly those requested."""
    n_days = (end - start).days + 1
    first_hour = datetime(start.year, start.month, start.day)
    expected = [(first_hour + timedelta(hours=h)).strftime("%Y-%m-%dT%H:%M") for h in range(24 * n_days)]

    hourly = location["hourly"]
    if location["utc_offset_seconds"] != 0 or hourly["time"] != expected:
        raise ValueError("Open-Meteo response does not cover the requested UTC hours")
    for name in HOURLY_VARIABLES:
        if len(hourly[name]) != len(expected):
            raise ValueError(f"Open-Meteo response has an incomplete series: {name}")

    # generationtime_ms differs on every request and says nothing about the weather.
    common = {k: v for k, v in location.items() if k not in ("hourly", "generationtime_ms")}
    for day in range(n_days):
        hours = slice(24 * day, 24 * (day + 1))
        payload = {**common, "hourly": {name: values[hours] for name, values in hourly.items()}}
        yield start + timedelta(days=day), payload


def build_rows(zones, locations, start, end):
    if len(locations) != len(zones):
        raise ValueError(f"Requested {len(zones)} zones, Open-Meteo returned {len(locations)}")
    return [
        (zone_id, day, Json(payload))
        for (zone_id, *_), location in zip(zones, locations)
        for day, payload in split_by_day(location, start, end)
    ]


def parse_args():
    parser = argparse.ArgumentParser(description="Load Open-Meteo weather into raw.weather")
    parser.add_argument("--start", type=date.fromisoformat, help="first UTC date (default: continue from last load)")
    parser.add_argument("--end", type=date.fromisoformat, help="last UTC date (default: yesterday)")
    return parser.parse_args()


def main():
    setup_logging()
    args = parse_args()
    started = time.monotonic()
    batch_id = new_batch_id()

    # Today is excluded: the API fills hours that have not happened yet with forecasts.
    yesterday = datetime.now(timezone.utc).date() - timedelta(days=1)
    end = args.end or yesterday
    if end > yesterday:
        sys.exit(f"--end must be {yesterday} or earlier: later days are not complete yet")

    conn = get_connection()
    try:
        with conn:
            zones = get_zones(conn)
            start = args.start or choose_start(zones, get_first_order_date(conn)) if zones else None
        if start is None:
            sys.exit("No zones or orders found. Run scripts/generate_source_data.py first.")
        if start > end:
            sys.exit(f"Nothing to load: start {start} is after end {end}")

        # No transaction is open while waiting for the API.
        rows = build_rows(zones, fetch(zones, start, end), start, end)
        with conn:
            written = upsert(
                conn, "raw.weather", ["zone_id", "weather_date"],
                ["zone_id", "weather_date", "payload"], rows, batch_id,
            )
    finally:
        conn.close()

    log.info(
        "batch_id=%s start=%s end=%s zones=%d written=%d duration=%.2fs",
        batch_id, start, end, len(zones), written, time.monotonic() - started,
    )


if __name__ == "__main__":
    main()
