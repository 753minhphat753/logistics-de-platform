"""Driver shifts for the simulated company, and the CSV files it would export.

Used by generate_source_data.py, so that orders and schedules agree.
"""
import csv
import io
from datetime import datetime, time, timedelta

# name -> (start, end); together they cover all hours in which orders are created
SHIFTS = {
    "morning": (time(6), time(14)),
    "evening": (time(14), time(23)),
}

CORE_DRIVERS_PER_ZONE = 4  # two per shift with different days off, so no zone is ever empty
N_TRANSFERS = 10  # drivers who move to another zone for good during the period

HEADER = ["driver_id", "driver_name", "hire_date", "shift_date", "shift_start", "shift_end", "assigned_zone"]
RENAMED_HEADER = ["DriverID", "Name", "HireDate", "Date", "Start", "End", "Zone"]

# defect -> (number of files, description)
FILE_DEFECTS = {
    "MISSING_FILE": (2, "no file was exported for the day"),
    "BROKEN_FILE": (2, "file lacks a required column or is cut off"),
    "RENAMED_COLUMNS": (6, "file uses different column names"),
    "OTHER_DATE_FORMAT": (9, "dates as DD/MM/YYYY and times as HH:MM AM/PM"),
    "DUPLICATE_ROWS": (8, "three rows appear twice"),
    "DRIVER_IN_TWO_ZONES": (10, "one driver is assigned to two zones in the same shift"),
    "REPEATED_EXPORT": (2, "the same content is exported again under another name"),
}
UNUSABLE = ("MISSING_FILE", "BROKEN_FILE")


def shift_at(moment):
    """Return the name of the shift that covers a point in time."""
    for name, (start, end) in SHIFTS.items():
        if start <= moment.time() < end:
            return name
    raise ValueError(f"No shift covers {moment}")


def plan_transfers(drivers, core_ids, zone_ids, first_day, n_days, rng):
    """Move some drivers to a new zone. Return {driver_id: (first day in new zone, old zone)}."""
    candidates = [d for d in drivers if d["is_active"] and d["driver_id"] not in core_ids]
    transfers = {}
    for d in rng.sample(candidates, min(N_TRANSFERS, len(candidates))):
        old_zone = d["current_zone_id"]
        moved_on = first_day + timedelta(days=rng.randint(15, n_days - 15))
        transfers[d["driver_id"]] = (moved_on, old_zone)
        d["current_zone_id"] = rng.choice([z for z in zone_ids if z != old_zone])
    return transfers


def make_schedule(drivers, core_ids, zone_ids, first_day, n_days, rng):
    """Return {(date, shift name): {driver_id: zone_id}}.

    Every active driver works six days a week and alternates weekly between shifts.
    """
    transfers = plan_transfers(drivers, core_ids, zone_ids, first_day, n_days, rng)
    rhythm = {}
    for d in drivers:
        if d["driver_id"] in core_ids:
            position = (d["driver_id"] - 1) // len(zone_ids)
            rhythm[d["driver_id"]] = (position % 2, position)
        elif d["is_active"]:
            rhythm[d["driver_id"]] = (rng.randint(0, 1), rng.randint(0, 6))

    names = list(SHIFTS)
    schedule = {}
    for day in (first_day + timedelta(days=i) for i in range(n_days)):
        for name in names:
            schedule[day, name] = {}
        week = day.isocalendar().week
        for d in drivers:
            if d["driver_id"] not in rhythm:
                continue
            group, day_off = rhythm[d["driver_id"]]
            if day.weekday() == day_off:
                continue
            moved_on, old_zone = transfers.get(d["driver_id"], (first_day, None))
            zone_id = old_zone if day < moved_on else d["current_zone_id"]
            schedule[day, names[(group + week) % 2]][d["driver_id"]] = zone_id
    return schedule


def plan_file_defects(days, rng):
    """Choose the days whose file gets a defect. Each file has at most one."""
    chosen = rng.sample(days, sum(n for n, _ in FILE_DEFECTS.values()))
    plan = {}
    for name, (n, _) in FILE_DEFECTS.items():
        plan[name], chosen = sorted(chosen[:n]), chosen[n:]
    return plan


def to_csv(header, rows):
    buffer = io.StringIO()
    csv.writer(buffer, lineterminator="\n").writerows([header, *rows])
    return buffer.getvalue()


def make_files(schedule, drivers, zones, defect_plan, rng):
    """Return {file name: text}, one file per day, with the planned defects applied."""
    drivers_by_id = {d["driver_id"]: d for d in drivers}
    zone_names = {z["zone_id"]: z["zone_name"] for z in zones}
    defect_of = {day: name for name, days in defect_plan.items() for day in days}

    files = {}
    for day in sorted({day for day, _ in schedule}):
        defect = defect_of.get(day)
        if defect == "MISSING_FILE":
            continue

        other_format = defect == "OTHER_DATE_FORMAT"
        date_format = "%d/%m/%Y" if other_format else "%Y-%m-%d"
        time_format = "%I:%M %p" if other_format else "%H:%M"
        rows = [
            [
                driver_id,
                drivers_by_id[driver_id]["driver_name"],
                drivers_by_id[driver_id]["hire_date"].strftime(date_format),
                day.strftime(date_format),
                datetime.combine(day, start).strftime(time_format),
                datetime.combine(day, end).strftime(time_format),
                zone_names[zone_id],
            ]
            for name, (start, end) in SHIFTS.items()
            for driver_id, zone_id in schedule[day, name].items()
        ]

        header = RENAMED_HEADER if defect == "RENAMED_COLUMNS" else HEADER
        if defect == "DUPLICATE_ROWS":
            rows += rng.sample(rows, 3)
        elif defect == "DRIVER_IN_TWO_ZONES":
            row = rng.choice(rows)
            rows.append([*row[:-1], rng.choice([z for z in zone_names.values() if z != row[-1]])])

        text = to_csv(header, rows)
        if defect == "BROKEN_FILE":
            if day == defect_plan[defect][0]:
                text = to_csv(header[:-1], [row[:-1] for row in rows])  # no assigned_zone
            else:
                text = text[: text.rindex(",", 0, len(text) * 2 // 3)]  # cut off inside a row

        files[f"schedule_{day}.csv"] = text
        if defect == "REPEATED_EXPORT":
            files[f"schedule_{day}_copy.csv"] = text
    return files
