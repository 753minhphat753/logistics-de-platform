# Requirements

The single source of truth for business questions, KPI definitions and scope. Sources 2–4 and everything after the raw layer are planned, not built. IDs (BQ, KPI, FR, NFR, OQ) are referenced from other documents.

## 1. Business questions

Every table and column must trace back to one of these questions.

| ID | Question |
|---|---|
| **Operations** | *Decides which zones to reinforce, several times a day* |
| BQ-OPS-1 | What is today's on-time rate for each zone? |
| BQ-OPS-2 | Which zones are noticeably below their own normal level (same weekday, last 4 weeks)? |
| BQ-OPS-3 | Is a struggling zone understaffed, i.e. are orders per on-shift driver unusually high? |
| BQ-OPS-4 | Where is the weather currently bad, and is the late rate higher there? |
| **Finance** | *Controls delivery cost, weekly and monthly* |
| BQ-FIN-1 | What is the average delivery cost per order this month? |
| BQ-FIN-2 | Which zones cost more per order than the city-wide average, and by what percentage? |
| BQ-FIN-3 | Is a cost increase driven by longer distances or by something else? |
| BQ-FIN-4 | How has cost per delivery changed over the last 8 weeks? |
| **Customer service** | *Explains late orders and decides compensation* |
| BQ-CS-1 | How many open orders are past their promised time, per zone? |
| BQ-CS-2 | By how many minutes was a specific order late? |
| BQ-CS-3 | Was there bad weather in the delivery zone at the time of this order? |
| BQ-CS-4 | Is this late order an isolated case or part of a bad day for the zone? |
| **Management** | *Sets targets and allocates resources, weekly and monthly* |
| BQ-MGT-1 | What is the system-wide OTIF rate this week? |
| BQ-MGT-2 | Which zones are best and worst on OTIF, and by how much? |
| BQ-MGT-3 | Is OTIF improving or declining over the last 12 weeks? |
| BQ-MGT-4 | Is there a large performance gap between drivers? |

"Currently" means the present state in real data. Predicting future delays is out of scope.

## 2. KPI definitions

Order statuses:

- **Completed:** `DELIVERED` with a non-null `delivered_time`
- **Open:** `CREATED`, `ASSIGNED`, `PICKED_UP`, `IN_TRANSIT`
- **Excluded from on-time rates:** `FAILED`, `CANCELLED`, and all open orders

| ID | KPI | Definition | Source |
|---|---|---|---|
| KPI-1 | On-time rate | Completed deliveries with `delivered_time <= promised_time + grace_minutes` / all completed deliveries | Orders |
| KPI-2 | OTIF rate | Completed deliveries that are on time **and** have `items_delivered = items_ordered` / all completed deliveries | Orders |
| KPI-3 | Average delay | Mean of `delivered_time - promised_time` in minutes, over late deliveries only | Orders |
| KPI-4 | Cost per delivery | Sum of `distance_km * cost_per_km + base_fee` / completed deliveries | Orders, parameters |
| KPI-5 | Distance per delivery | Haversine distance between pickup and drop-off; underestimates road distance | Orders |
| KPI-6 | Driver productivity | Completed deliveries per driver per day, and on-time rate per driver | Orders, schedules |
| KPI-7 | Zone load | Orders per on-shift driver, by zone and time window | Orders, schedules |
| KPI-8 | Late open orders | Open orders where `now > promised_time`, by zone | Orders |
| KPI-9 | Driver average speed | Mean `speed_kmh` of valid GPS events, by driver and time window | GPS |

Parameters, to be added to the configuration in V3:

| Parameter | Default |
|---|---|
| `grace_minutes` | 0 |
| `cost_per_km` | 4,000 VND |
| `base_fee` | 10,000 VND |

The cost model is a simulation, not accounting data. It is separate from `delivery_fee`, which is what the customer pays.

Shared rules:

- An order without `delivered_time` is never counted as late.
- Sources keep their own time convention. Staging converts everything to UTC; local time is derived in `dim_time`.
- Weather joins to a delivery on zone and the hour of `delivered_time`.
- Status changes that arrive after the daily load must still be picked up.

## 3. Data sources

### 3.1 Order database (PostgreSQL, simulated) — built

Incremental daily load using `updated_at`. Schema: [v1-design.md](v1-design.md). Known errors: [injected_defects.md](injected_defects.md).

### 3.2 Weather API (real) — V2

- **Fields:** `zone_id`, `observation_time`, `condition`, `temperature_c`, `precipitation_mm`; one request per zone centroid
- **Risks:** rate limits, missing hours, different timezone, schema changes, downtime
- **Handling:** keep the raw JSON, request an explicit timezone, flag missing weather instead of reusing old values

### 3.3 Driver schedules (CSV, simulated) — V2

- **Columns:** `driver_id`, `driver_name`, `hire_date`, `shift_date`, `shift_start`, `shift_end`, `assigned_zone`
- **Defects to inject:** mixed date formats, renamed columns, duplicate rows, missing files, a driver in two zones in one shift, orders whose driver is not in the schedule
- **Handling:** validate the schema before loading, track processed files, quarantine bad files

### 3.4 GPS events (files, simulated) — V7

- **Fields:** `driver_id`, `lat`, `lon`, `speed_kmh`, `event_timestamp`; about one ping per 10 seconds on shift
- **Defects to inject:** out-of-city coordinates, impossible speeds, wrong timestamps, duplicates, late arrivals, signal gaps
- **Handling:** deduplicate on `(driver_id, event_timestamp)`, aggregate on event time

### 3.5 Volumes

| | Baseline | V7 stress test |
|---|---|---|
| Drivers | 80 | ~500 |
| Orders per day | ~1,100 (100,000 over 90 days) | – |
| GPS events per day (10-hour shifts) | ~290,000 | ~1.8 million |

## 4. Functional requirements

| ID | Requirement | Version |
|---|---|---|
| FR-1 | Ingest orders incrementally every day | V1 |
| FR-2 | Ingest weather for every zone | V2 |
| FR-3 | Ingest driver schedules, tolerating known format differences | V2 |
| FR-4 | Ingest GPS events in 5–15 minute micro-batches | V7 |
| FR-5 | Land source values unmodified in raw, with load metadata, so later steps can be re-run | V1 |
| FR-6 | Convert timestamps to UTC and unify formats in staging | V3 |
| FR-7 | Compute distance, durations, delay, on-time, OTIF and cost per completed delivery | V3 |
| FR-8 | Provide `fact_delivery` with driver, zone, weather and time dimensions | V3, complete in V4 |
| FR-9 | Keep driver-to-zone history (SCD Type 2) | V4 |
| FR-10 | Provide SQL views for the KPIs | V3 |
| FR-11 | Expose open and overdue orders per zone | V3 |
| FR-12 | Write invalid records to an error table with a reason; never drop them silently | V6 |
| FR-13 | Aggregate GPS events by zone and time window | V7 |
| FR-14 | Run the pipeline on a schedule with dependencies and retries | V5 |

## 5. Non-functional requirements

| ID | Requirement | Version |
|---|---|---|
| NFR-1 | **Idempotency:** loading the same period twice gives the same business data and no duplicates | V1 |
| NFR-2 | **Freshness:** yesterday's orders available by 07:00 local time; GPS aggregates within 15 minutes plus processing time after a window closes | V5, V7 |
| NFR-3 | **Reliability:** up to 3 retries with backoff, then an alert; downstream tasks do not run on partial data | V5 |
| NFR-4 | **Data quality:** every injected defect type is detected and logged | V6 |
| NFR-5 | **Performance:** daily batch under 5 minutes, 100,000 orders under 15 minutes; reviewed after V3 | V3 |
| NFR-6 | **Scalability:** GPS processing handles more data than fits in single-machine pandas | V7 |
| NFR-7 | **Reproducibility:** the stack starts with one `docker compose up` | V8 |
| NFR-8 | **Observability:** each run logs rows in, rows out, rejected rows and duration | V1 onwards |
| NFR-9 | **Security:** no credentials in the repository | All |
| NFR-10 | **Cost:** stay in the cloud free tier; document estimated production cost | V9 |
| NFR-11 | **Testability:** small testable functions, with tests run in CI | V8 |

## 6. Planned warehouse model

Grain of `fact_delivery`: **one row per completed delivery**.

| Table | Content |
|---|---|
| `fact_delivery` | `order_id`, dimension keys, `distance_km`, `promised_minutes`, `actual_minutes`, `delay_minutes`, `is_on_time`, `is_otif`, `delivery_cost` |
| `dim_driver` | Name, hire date, assigned zone, active flag, validity dates (SCD Type 2) |
| `dim_zone` | Name, city, area, centroid |
| `dim_weather` | Condition, temperature and precipitation per zone and hour |
| `dim_time` | Date, weekday, holiday flag, hour bucket |
| `agg_gps_zone_window` | GPS metrics per zone and time window; separate because its grain differs (V7) |

`promised_minutes` and `actual_minutes` are measured from `pickup_time`.

## 7. Scope

**In scope:** the four sources above, the raw/staging/warehouse layers, orchestration, data quality checks, PySpark for GPS, Docker, tests, CI, a free-tier cloud proof of concept, and reporting views with a simple dashboard.

**Out of scope:** Kafka and true streaming ([ADR-001](decisions/001-micro-batch-vs-streaming.md)), machine learning and delay prediction, route optimisation, real-time dashboards, multiple cities or vehicle types, customer analytics, Kubernetes, NoSQL.

**Assumptions:** one city, timezone and currency (VND); a fixed set of 12 zones; one developer for about 4 months; business questions come from role analysis, not from real users.

## 8. Open questions

| ID | Question | Resolve in |
|---|---|---|
| OQ-1 | Does the weather API offer enough hourly history and rate limit for 12 zones? | V2 |
| OQ-2 | Is the real GPS volume large enough to justify Spark? | V7 |
| OQ-3 | Should `grace_minutes` be above zero? | V3 |
| OQ-4 | Late GPS events: drop, reprocess the window, or use a correction table? | V7 |
| OQ-5 | ETL or ELT for the main transformations? | V3 |
| OQ-6 | Do open orders belong in the warehouse, or only in a view? | V3 |
| OQ-7 | dbt tests, Great Expectations or custom quality checks? | V6 |
| OQ-8 | Which cloud provider fits the free tier best? | V9 |
| OQ-9 | How should `fact_delivery` handle orders corrected after loading, or with missing weather? | V3 |

## 9. Risks

- **Scope creep:** every new technology needs a decision record stating the problem it solves.
- **Limited time:** V0–V5 are the minimum viable project; V7 and V9 can shrink.
- **Synthetic data too clean:** mitigated by the injected defects.
- **Weather API changes or outages:** keep raw responses and a mock for tests.
