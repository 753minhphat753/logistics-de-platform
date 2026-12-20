# ADR-006: Weather from the Open-Meteo archive, stored as JSON per zone and day

**Status:** Accepted · 2026-12-20 · Relates to FR-2, FR-5, NFR-1 · Resolves OQ-1

## Context

Weather must be available for every zone and hour in which orders were delivered. Open-Meteo was checked on 2026-12-20 for the 12 zones and the 90 days of orders:

| Question | Finding |
|---|---|
| Coverage | All hours present for temperature, precipitation and weather code |
| Limits | 600 calls per minute and 10,000 per day. The 90-day request for all zones cost about 23 calls |
| Terms | Free without a key for non-commercial use; attribution required (CC BY 4.0) |
| Resolution | About 9 km: the 12 zones fall into only 5 grid cells |
| Recent data | Preliminary values are replaced by reanalysis about 5 days later |
| Current day | Hours that have not happened yet are filled with forecasts |

## Decision

- **Load once a day, up to yesterday (UTC)**, with one request for all zones. Today is excluded because it contains forecasts.
- **Continue from the last loaded day minus 7 days**, so preliminary values are replaced. The zone that is furthest behind sets the start, which gives new zones their full history.
- **Store one JSON payload per zone and UTC day** in `raw.weather`, upserted on `(zone_id, weather_date)`. Structure and values are kept as received, apart from the split into days and the removed `generationtime_ms`, which changes on every request.
- **Reject incomplete responses.** If a zone, an hour or a variable is missing, nothing is written. NULL values are accepted and left for staging to flag.
- **Retry 3 times** on connection errors, rate limiting (429) and server errors.

## Alternatives

| Option | Why not |
|---|---|
| Typed hourly columns in raw | A new or changed field would be lost or break the load; unpacking belongs to staging |
| One row per API response | Overlapping date ranges make reloading without duplicates difficult |
| Hourly polling | Only needed for live weather, which this endpoint does not provide |

## Consequences

- Reloading any period is safe: `--start` and `--end` reload a range.
- A missing day inside the loaded range is not refilled automatically. [raw_weather.sql](../../sql/checks/raw_weather.sql) reports it.
- Neighbouring zones often share the same rain values, so differences between zones are mostly not observable.
- BQ-OPS-4 ("where is the weather *currently* bad") can only be answered up to yesterday. Live weather would need Open-Meteo's forecast endpoint.

## For staging (V3)

`precipitation` is the sum of the **preceding** hour: the value at 11:00 covers 10:00–11:00. A delivery at 10:20 therefore needs the precipitation labelled 11:00, but the temperature labelled 10:00.
