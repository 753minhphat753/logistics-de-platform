# ADR-008: Driver schedules from CSV files

**Status:** Accepted · 2026-12-20 · Relates to FR-3, FR-5, NFR-1

## Context

Schedules are exported by hand, one CSV file per day. Files are missing, repeated, cut off, or use other column names and date formats. They must also agree with the orders: a driver can only deliver while on shift.

## Decision

**Generation**

- One script creates the schedule first and then gives each order to a driver on shift, 90% of the time from the same zone.
- Every zone always has at least one driver on shift. Ten drivers move to another zone for good, which V4 needs for driver history.

**Loading**

- **A file is identified by its SHA-256 checksum**, not its name. A repeated export is skipped; a corrected file is loaded.
- **A file is accepted or quarantined as a whole.** Known variations (two column layouts, two date formats) are accepted. Anything else, such as an unknown column, an incomplete row or another date format, quarantines the file with a reason in `raw.schedule_files`, and none of its rows are loaded.
- **Rows are stored as JSON with the file's own column names.** Staging unifies names and formats.
- **One transaction per file**, so one failure does not undo the others.

**Staging**

- If a day has several files, the one loaded last replaces the others.
- Identical rows are merged. A driver listed in two zones at once is kept in both, and counts as half a driver in each.

## Alternatives

| Option | Why not |
|---|---|
| Track files by name | Misses corrected files with the same name and reloads copies with another name |
| Load the good rows of a bad file | A cut-off file would look complete and make zones appear understaffed |
| Guess unknown date formats | 03/04 can be 3 April or 4 March; a wrong guess is worse than no data |
| Generate schedules independently of orders | Drivers would deliver on their days off, and KPI-7 would be meaningless |

## Consequences

- A day without a usable file has no zone load. [schedules.sql](../../sql/checks/schedules.sql) lists such days.
- A new column layout or date format needs a change in both `load_schedules.py` and `01_staging.sql`.
- If a correction is undone by exporting the original content again, that file is skipped as already seen.
