# ADR-003: Synthetic data with known defects

**Status:** Accepted · 2026-10-24 · Relates to FR-1, NFR-4

## Context

Real delivery data is confidential. The project needs data that is reproducible, shows meaningful patterns, and contains errors whose exact number is known.

## Decision

Write a generator instead of using a public dataset.

- **Reproducible:** fixed seed, fixed dates and a pinned Faker version.
- **Clean first, then corrupted:** defects are injected in memory before the insert, because an `UPDATE` would fire the trigger and overwrite `updated_at`.
- **At most one defect per order**, so detected counts can be compared exactly with the answer key.
- **Safe to run:** the script refuses to load into non-empty tables unless `--reset` is given.

Patterns are listed in [v1-design.md](../v1-design.md), defects in [injected_defects.md](../injected_defects.md).

## Alternatives

| Option | Why not |
|---|---|
| Public dataset (Olist, NYC Taxi) | Does not match the last-mile schema, and its errors are not known in advance |
| Clean data only | Cannot show that quality checks work |

## Known limitations

- Orders are spread evenly over customers and weekdays.
- Delays do not depend on weather, distance or driver. Until that changes, BQ-OPS-4 and BQ-MGT-4 will show no real effect; revisit in V2.
- Duplicate orders and `items_delivered > items_ordered` are not injected.
