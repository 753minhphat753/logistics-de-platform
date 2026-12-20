"""Generate the order database (source schema) and the driver schedule files.

    python scripts/generate_source_data.py --reset               # with intentional defects
    python scripts/generate_source_data.py --reset --no-defects  # clean data only
"""
import argparse
import json
import logging
import math
import random
import sys
from datetime import datetime, timedelta
from pathlib import Path

from faker import Faker
from psycopg2.extras import execute_values

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from config.db import get_connection  # noqa: E402
from scripts.driver_schedules import (  # noqa: E402
    CORE_DRIVERS_PER_ZONE, FILE_DEFECTS, UNUSABLE, make_files, make_schedule, plan_file_defects, shift_at,
)

log = logging.getLogger("generator")

DATA_DIR = ROOT / "data"  # gitignored
SCHEDULE_DIR = DATA_DIR / "schedules"

# All timestamps are Vietnam local time (UTC+7), naive.
START = datetime(2026, 7, 1)
DAYS = 90
END = START + timedelta(days=DAYS)

ZONES = [
    # name, area_km2 (approximate), demand weight, extra late probability, approximate centroid lat/lon
    ("Quan 1", 7.73, 12, 0.02, 10.7757, 106.7004),
    ("Quan 3", 4.92, 8, 0.01, 10.7844, 106.6844),
    ("Quan 5", 4.27, 5, 0.00, 10.7540, 106.6634),
    ("Quan 7", 35.69, 9, 0.03, 10.7340, 106.7216),
    ("Quan 10", 5.72, 6, 0.00, 10.7746, 106.6679),
    ("Binh Thanh", 20.76, 11, 0.02, 10.8106, 106.7091),
    ("Phu Nhuan", 4.88, 6, 0.00, 10.7992, 106.6803),
    ("Go Vap", 19.74, 8, 0.03, 10.8387, 106.6653),
    ("Tan Binh", 22.38, 9, 0.03, 10.8015, 106.6526),
    ("Thu Duc", 211.56, 10, 0.07, 10.8494, 106.7537),
    ("Binh Tan", 51.89, 6, 0.06, 10.7653, 106.6038),
    ("Quan 12", 52.78, 5, 0.06, 10.8672, 106.6413),
]

HOURS = list(range(7, 22))
HOUR_WEIGHTS = [2, 3, 4, 6, 9, 10, 6, 4, 4, 5, 7, 10, 9, 5, 2]
PEAK_HOURS = {11, 12, 18, 19}

KM_PER_DEG_LAT = 111.32
SHORT_DELIVERY_RATE = 0.05  # share of multi-item deliveries with items missing

# Rates are relative to the number of orders (customers for DUPLICATE_CUSTOMER).
DEFECT_RATES = {
    "DELIVERED_NO_TIME": 0.02,
    "DELIVERED_BEFORE_PICKUP": 0.01,
    "STATUS_TIME_MISMATCH": 0.005,
    "DRIVER_MISSING": 0.01,
    "FEE_MISSING": 0.02,
    "LATE_UPDATED": 0.03,
    "DRIVER_NOT_SCHEDULED": 0.005,
    "DUPLICATE_CUSTOMER": 0.01,
}

DEFECT_DESCRIPTIONS = {
    "DELIVERED_NO_TIME": "status = DELIVERED but delivered_time is NULL",
    "DELIVERED_BEFORE_PICKUP": "delivered_time earlier than pickup_time",
    "STATUS_TIME_MISMATCH": "status is FAILED/CANCELLED but delivered_time is set",
    "DRIVER_MISSING": "status = DELIVERED but driver_id is NULL",
    "FEE_MISSING": "delivery_fee is NULL",
    "LATE_UPDATED": "updated_at is 1-5 days after delivered_time (late update)",
    "DRIVER_NOT_SCHEDULED": "driver has no shift when the order is created",
    "DUPLICATE_CUSTOMER": "customer shares phone and name with another customer id",
}


# ---------------------------------------------------------------- reference data
def make_reference_data(rng, fake, n_drivers, n_customers):
    zones = [
        {
            "zone_id": i + 1, "zone_name": z[0], "city": "HCMC", "area_km2": z[1],
            "centroid_lat": z[4], "centroid_lon": z[5],
        }
        for i, z in enumerate(ZONES)
    ]
    zone_ids = [z["zone_id"] for z in zones]
    zone_weights = [z[2] for z in ZONES]

    # The first drivers are spread evenly, so that every zone has a core team.
    core_ids = set(range(1, CORE_DRIVERS_PER_ZONE * len(zones) + 1))
    drivers = []
    for i in range(1, n_drivers + 1):
        is_core = i in core_ids
        drivers.append({
            "driver_id": i,
            "driver_name": fake.name(),
            "hire_date": (datetime(2023, 1, 1) + timedelta(days=rng.randint(0, 1250))).date(),
            "current_zone_id": (
                zone_ids[(i - 1) % len(zone_ids)] if is_core else rng.choices(zone_ids, weights=zone_weights)[0]
            ),
            "is_active": is_core or rng.random() < 0.75,
        })

    phones = set()
    customers = []
    for i in range(1, n_customers + 1):
        while True:
            phone = f"0{rng.choice(['90', '91', '93', '97', '98'])}{rng.randint(1000000, 9999999)}"
            if phone not in phones:
                phones.add(phone)
                break
        customers.append({
            "customer_id": i,
            "customer_name": fake.name(),
            "phone": phone,
            "created_at": datetime(2025, 1, 1)
            + timedelta(days=rng.randint(0, 545), seconds=rng.randint(0, 86399)),
        })

    schedule = make_schedule(drivers, core_ids, zone_ids, START.date(), DAYS, rng)

    ctx = {
        "zone_ids": zone_ids,
        "zone_weights": zone_weights,
        "late_bonus": {i + 1: z[3] for i, z in enumerate(ZONES)},
        "schedule": schedule,
        "active_driver_ids": [d["driver_id"] for d in drivers if d["is_active"]],
        "n_customers": n_customers,
    }
    return zones, drivers, customers, ctx


# ---------------------------------------------------------------- orders
def make_order(order_id, rng, ctx):
    zone_id = rng.choices(ctx["zone_ids"], weights=ctx["zone_weights"])[0]
    hour = rng.choices(HOURS, weights=HOUR_WEIGHTS)[0]
    created = START + timedelta(
        days=rng.randint(0, DAYS - 1),
        hours=hour,
        minutes=rng.randint(0, 59),
        seconds=rng.randint(0, 59),
    )
    promised = created + timedelta(minutes=rng.choice([45, 60, 90, 120]))
    fee = rng.randrange(15000, 60001, 1000)
    in_flight = created >= END - timedelta(days=1) and rng.random() < 0.4

    def pick_driver():
        on_shift = ctx["schedule"][created.date(), shift_at(created)]
        if rng.random() < 0.9:
            return rng.choice([d for d, zone in on_shift.items() if zone == zone_id])
        return rng.choice(list(on_shift))

    if in_flight:
        # Legitimate NULLs: these orders are still being processed.
        status = rng.choice(["CREATED", "ASSIGNED", "PICKED_UP", "IN_TRANSIT"])
        driver_id = None if status == "CREATED" else pick_driver()
        pickup = None if status in ("CREATED", "ASSIGNED") else created + timedelta(minutes=rng.randint(5, 30))
        delivered = None
        updated = created + timedelta(minutes=rng.randint(1, 30))
    else:
        status = rng.choices(["DELIVERED", "FAILED", "CANCELLED"], weights=[93, 4, 3])[0]
        if status == "CANCELLED":
            driver_id = pick_driver() if rng.random() < 0.4 else None
            pickup = None
            delivered = None
            updated = created + timedelta(minutes=rng.randint(2, 20))
        else:
            driver_id = pick_driver()
            pickup = created + timedelta(minutes=rng.randint(5, 30))
            if status == "FAILED":
                delivered = None
                updated = pickup + timedelta(minutes=rng.randint(20, 90))
            else:
                p_late = 0.10 + ctx["late_bonus"][zone_id] + (0.08 if hour in PEAK_HOURS else 0.0)
                delay = rng.randint(5, 60) if rng.random() < p_late else -rng.randint(0, 25)
                delivered = max(promised + timedelta(minutes=delay), pickup + timedelta(minutes=10))
                updated = delivered + timedelta(seconds=rng.randint(0, 300))

    return {
        "order_id": order_id,
        "customer_id": rng.randint(1, ctx["n_customers"]),
        "driver_id": driver_id,
        "zone_id": zone_id,
        "pickup_time": pickup,
        "promised_time": promised,
        "delivered_time": delivered,
        "status": status,
        "delivery_fee": fee,
        "created_at": created,
        "updated_at": updated,
    }


def offset_point(lat, lon, distance_km, angle):
    """Move a point by distance_km in the direction of angle (radians)."""
    return (
        round(lat + distance_km * math.sin(angle) / KM_PER_DEG_LAT, 6),
        round(lon + distance_km * math.cos(angle) / (KM_PER_DEG_LAT * math.cos(math.radians(lat))), 6),
    )


def add_items_and_coordinates(orders, zones, rng):
    """Add item counts and coordinates. Zones are approximated as circles of equal area."""
    zones_by_id = {z["zone_id"]: z for z in zones}
    for o in orders:
        ordered = rng.randint(1, 5)
        delivered = None
        if o["status"] == "DELIVERED":
            is_short = ordered > 1 and rng.random() < SHORT_DELIVERY_RATE
            delivered = rng.randint(1, ordered - 1) if is_short else ordered
        o["items_ordered"] = ordered
        o["items_delivered"] = delivered

        zone = zones_by_id[o["zone_id"]]
        radius_km = math.sqrt(zone["area_km2"] / math.pi)
        # sqrt() spreads points evenly over the circle instead of clustering at the centre
        o["dropoff_lat"], o["dropoff_lon"] = offset_point(
            zone["centroid_lat"], zone["centroid_lon"],
            radius_km * math.sqrt(rng.random()), rng.uniform(0, 2 * math.pi),
        )
        o["pickup_lat"], o["pickup_lon"] = offset_point(
            o["dropoff_lat"], o["dropoff_lon"], rng.uniform(0.5, 8.0), rng.uniform(0, 2 * math.pi),
        )


# ---------------------------------------------------------------- defects
def inject_defects(orders, customers, ctx, days_without_schedule, rng):
    """Corrupt a known number of rows in memory. Each order gets at most one defect."""
    n = len(orders)
    used = set()
    ids = {}

    def count(name):
        return round(DEFECT_RATES[name] * n)

    def pick(name, eligible, k):
        pool = [o for o in eligible if o["order_id"] not in used]
        chosen = rng.sample(pool, min(k, len(pool)))
        for o in chosen:
            used.add(o["order_id"])
        ids[name] = sorted(o["order_id"] for o in chosen)
        return chosen

    delivered = [o for o in orders if o["status"] == "DELIVERED"]

    for o in pick("DELIVERED_NO_TIME", delivered, count("DELIVERED_NO_TIME")):
        o["delivered_time"] = None

    for o in pick("DELIVERED_BEFORE_PICKUP", delivered, count("DELIVERED_BEFORE_PICKUP")):
        o["delivered_time"] = o["pickup_time"] - timedelta(minutes=rng.randint(5, 120))

    failed_or_cancelled = [o for o in orders if o["status"] in ("FAILED", "CANCELLED")]
    for o in pick("STATUS_TIME_MISMATCH", failed_or_cancelled, count("STATUS_TIME_MISMATCH")):
        o["delivered_time"] = o["promised_time"] + timedelta(minutes=10)

    for o in pick("DRIVER_MISSING", delivered, count("DRIVER_MISSING")):
        o["driver_id"] = None

    for o in pick("FEE_MISSING", orders, count("FEE_MISSING")):
        o["delivery_fee"] = None

    late_eligible = [
        o for o in delivered
        if o["delivered_time"] is not None and o["delivered_time"] <= END - timedelta(days=6)
    ]
    for o in pick("LATE_UPDATED", late_eligible, count("LATE_UPDATED")):
        o["updated_at"] = o["delivered_time"] + timedelta(
            days=rng.randint(1, 5), minutes=rng.randint(1, 1439)
        )

    # Not on days without a usable schedule file, where the defect could not be detected.
    with_schedule = [
        o for o in orders
        if o["driver_id"] is not None and o["created_at"].date() not in days_without_schedule
    ]
    for o in pick("DRIVER_NOT_SCHEDULED", with_schedule, count("DRIVER_NOT_SCHEDULED")):
        on_shift = ctx["schedule"][o["created_at"].date(), shift_at(o["created_at"])]
        o["driver_id"] = rng.choice([d for d in ctx["active_driver_ids"] if d not in on_shift])

    # Duplicate customers: same phone and name, different customer_id.
    k = round(DEFECT_RATES["DUPLICATE_CUSTOMER"] * len(customers))
    sample = rng.sample(customers, 2 * k)
    dups, originals = sample[:k], sample[k:]
    for d, o in zip(dups, originals):
        d["phone"] = o["phone"]
        d["customer_name"] = o["customer_name"]
    ids["DUPLICATE_CUSTOMER"] = sorted(d["customer_id"] for d in dups)

    return ids


# ---------------------------------------------------------------- loading
ORDER_COLS = [
    "order_id", "customer_id", "driver_id", "zone_id", "pickup_time", "promised_time",
    "delivered_time", "status", "items_ordered", "items_delivered", "pickup_lat", "pickup_lon",
    "dropoff_lat", "dropoff_lon", "delivery_fee", "created_at", "updated_at",
]
ZONE_COLS = ["zone_id", "zone_name", "city", "area_km2", "centroid_lat", "centroid_lon"]


def load_all(cur, zones, drivers, customers, orders):
    execute_values(
        cur,
        f"INSERT INTO source.zones ({', '.join(ZONE_COLS)}) VALUES %s",
        [tuple(z[c] for c in ZONE_COLS) for z in zones],
    )
    execute_values(
        cur,
        "INSERT INTO source.drivers (driver_id, driver_name, hire_date, current_zone_id, is_active) VALUES %s",
        [(d["driver_id"], d["driver_name"], d["hire_date"], d["current_zone_id"], d["is_active"]) for d in drivers],
    )
    execute_values(
        cur,
        "INSERT INTO source.customers (customer_id, customer_name, phone, created_at) VALUES %s",
        [(c["customer_id"], c["customer_name"], c["phone"], c["created_at"]) for c in customers],
        page_size=5000,
    )
    execute_values(
        cur,
        f"INSERT INTO source.orders ({', '.join(ORDER_COLS)}) VALUES %s",
        [tuple(o[c] for c in ORDER_COLS) for o in orders],
        page_size=5000,
    )
    # Explicit ids were inserted, so move the sequences forward.
    for table, col in [("zones", "zone_id"), ("drivers", "driver_id"),
                       ("customers", "customer_id"), ("orders", "order_id")]:
        cur.execute(
            f"SELECT setval(pg_get_serial_sequence('source.{table}', '{col}'), "
            f"(SELECT MAX({col}) FROM source.{table}))"
        )


def write_schedule_files(files):
    SCHEDULE_DIR.mkdir(parents=True, exist_ok=True)
    for old in SCHEDULE_DIR.glob("schedule_*.csv"):
        old.unlink()
    for name, text in files.items():
        (SCHEDULE_DIR / name).write_text(text, encoding="utf-8", newline="\n")
    log.info("Wrote %d schedule files to %s", len(files), SCHEDULE_DIR)


def write_answer_key(args, defect_ids, file_defects):
    summary = {
        "seed": args.seed,
        "n_orders": args.orders,
        "n_customers": args.customers,
        "defects": {
            name: {
                "description": DEFECT_DESCRIPTIONS[name],
                "rate": DEFECT_RATES[name],
                "count": len(ids),
            }
            for name, ids in defect_ids.items()
        },
        "schedule_file_defects": {
            name: {
                "description": FILE_DEFECTS[name][1],
                "days": [day.isoformat() for day in days],
            }
            for name, days in file_defects.items()
        },
    }
    docs_path = ROOT / "docs" / "injected_defects.json"
    docs_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")

    DATA_DIR.mkdir(exist_ok=True)
    (DATA_DIR / "defect_ids.json").write_text(json.dumps(defect_ids), encoding="utf-8")
    log.info("Answer key written: %s", docs_path)


def main():
    parser = argparse.ArgumentParser(description="Generate synthetic source data")
    parser.add_argument("--orders", type=int, default=100000)
    parser.add_argument("--drivers", type=int, default=80)
    parser.add_argument("--customers", type=int, default=20000)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("--reset", action="store_true", help="truncate source tables first")
    parser.add_argument("--no-defects", action="store_true", help="generate clean data only")
    args = parser.parse_args()
    min_drivers = CORE_DRIVERS_PER_ZONE * len(ZONES)
    if args.drivers < min_drivers:
        parser.error(f"--drivers must be at least {min_drivers} to staff every zone")

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")

    rng = random.Random(args.seed)
    fake = Faker("vi_VN")
    fake.seed_instance(args.seed)

    zones, drivers, customers, ctx = make_reference_data(rng, fake, args.drivers, args.customers)
    orders = [make_order(i, rng, ctx) for i in range(1, args.orders + 1)]
    # Separate generator, so these columns do not shift the random sequence above.
    add_items_and_coordinates(orders, zones, random.Random(args.seed + 1))
    log.info("Generated %d orders (clean)", len(orders))

    defect_ids, file_defects = {}, {}
    if not args.no_defects:
        file_defects = plan_file_defects([START.date() + timedelta(days=i) for i in range(DAYS)], rng)
        days_without_schedule = {day for name in UNUSABLE for day in file_defects[name]}
        defect_ids = inject_defects(orders, customers, ctx, days_without_schedule, rng)
        for name, ids in defect_ids.items():
            log.info("Injected %-26s %d", name, len(ids))

    schedule_files = make_files(ctx["schedule"], drivers, zones, file_defects, rng)

    conn = get_connection()
    try:
        with conn:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT (SELECT count(*) FROM source.orders) + (SELECT count(*) FROM source.zones)"
                    " + (SELECT count(*) FROM source.drivers) + (SELECT count(*) FROM source.customers)"
                )
                existing = cur.fetchone()[0]
                if existing and not args.reset:
                    log.error("Source tables are not empty. Re-run with --reset to reload.")
                    sys.exit(1)
                if args.reset:
                    cur.execute(
                        "TRUNCATE source.orders, source.drivers, source.customers, source.zones "
                        "RESTART IDENTITY CASCADE"
                    )
                load_all(cur, zones, drivers, customers, orders)
        log.info("Loaded data into source schema")
    finally:
        conn.close()

    write_schedule_files(schedule_files)
    if defect_ids:
        write_answer_key(args, defect_ids, file_defects)


if __name__ == "__main__":
    main()
