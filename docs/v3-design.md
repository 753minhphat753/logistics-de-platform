# V3 design: raw layer to KPIs

| Part | Status |
|---|---|
| Staging for orders, weather and driver schedules | Done |
| Star schema, with current driver data only | Done; driver history follows in V4 |
| KPI views | Done |

```mermaid
flowchart LR
    RO["raw.orders"] --> SO["staging.orders<br/>UTC, quality issues"]
    RW["raw.weather"] --> SW["staging.weather<br/>one row per hour"]
    RR["raw.zones<br/>raw.drivers"] --> D["dimensions"]
    RS["raw.driver_schedule"] --> SS["staging.driver_schedule<br/>one row per driver and shift"]
    SW --> D
    SO --> F["fact_delivery"]
    D --> F
    F --> V["views"]
    SO -->|"open orders, zone load"| V
    SS -->|"zone load"| V
```

[build_warehouse.py](../transformation/build_warehouse.py) runs the files in [transformation/sql/](../transformation/sql) in order. The reasoning is in [ADR-007](decisions/007-transformation.md).

## 1. Star schema

```mermaid
erDiagram
    DIM_ZONE ||--o{ FACT_DELIVERY : "delivered in"
    DIM_DRIVER ||--o{ FACT_DELIVERY : "delivered by"
    DIM_TIME ||--o{ FACT_DELIVERY : "hour of delivery"
    DIM_WEATHER ||--o{ FACT_DELIVERY : "weather in that hour"

    FACT_DELIVERY {
        bigint order_id PK
        int driver_id FK
        int zone_id FK
        int time_key FK
        int weather_key FK
        timestamptz promised_time
        timestamptz delivered_time
        numeric distance_km
        numeric promised_minutes
        numeric actual_minutes
        numeric delay_minutes
        boolean is_on_time
        boolean is_otif
        numeric delivery_cost
    }
    DIM_ZONE {
        int zone_id PK
        text zone_name
        text city
        numeric area_km2
    }
    DIM_DRIVER {
        int driver_id PK
        text driver_name
        date hire_date
        int current_zone_id
        boolean is_active
    }
    DIM_TIME {
        int time_key PK "YYYYMMDDHH, local"
        date date
        int hour
        text hour_bucket
        boolean is_weekend
        boolean is_holiday
        date week_start
        date month_start
    }
    DIM_WEATHER {
        int weather_key PK
        int zone_id
        timestamptz hour_start
        text condition
        numeric temperature_c
        numeric precipitation_mm
        boolean is_bad_weather
    }
```

Grain of `fact_delivery`: one row per completed delivery. Key `-1` in `dim_driver` and `dim_weather` means unknown, so deliveries with missing context still count.

## 2. From 100,000 orders to 89,602 deliveries

| Step | Orders |
|---|---|
| All orders | 100,000 |
| Not delivered (failed, cancelled, open) | −7,398 |
| `DELIVERED_NO_TIME`: cannot be timed | −2,000 |
| `DELIVERED_BEFORE_PICKUP`: the delivery time is wrong | −1,000 |
| **`fact_delivery`** | **89,602** |

Excluded orders stay in `staging.orders` with the reason in `quality_issues`. The 1,000 `DRIVER_MISSING` deliveries are kept with an unknown driver. `DRIVER_NOT_SCHEDULED` orders are kept as recorded: either the order or the schedule is wrong, and the data cannot tell which. `FEE_MISSING` does not matter here, because no KPI uses `delivery_fee`.

## 3. Views

| View (`warehouse.`) | Answers |
|---|---|
| `v_zone_daily` | BQ-OPS-1, BQ-MGT-2 |
| `v_zone_vs_normal` | BQ-OPS-2 |
| `v_zone_load` | BQ-OPS-3 |
| `v_weather_impact` | BQ-OPS-4, historical only |
| `v_weekly` | BQ-MGT-1, BQ-MGT-3, BQ-FIN-4 |
| `v_zone_cost_monthly` | BQ-FIN-1, BQ-FIN-2, BQ-FIN-3 |
| `v_driver_daily` | BQ-MGT-4 |
| `v_late_open_orders` | BQ-CS-1 |
| `v_delivery_details` | BQ-CS-2, BQ-CS-3, BQ-CS-4 |

## 4. Verification

| Check | Result |
|---|---|
| KPIs recomputed directly from raw ([warehouse.sql](../sql/checks/warehouse.sql)) | Identical: 83.52% on time, 80.22% OTIF |
| Detected quality issues against the answer key | All six order defects and all seven schedule file defects match exactly |
| Rebuild without changes | Identical fact and weather rows |
| Failure during the build | Previous version stays in place |
| Rebuild time for 100,000 orders | About 15 seconds (NFR-5 target: 15 minutes) |

## 5. Reading the results

- **Weather:** deliveries in bad weather are late slightly more often (17.0% against 16.5%), but the generator does not model rain at all. The gap comes from the hour of day and from chance, and must not be read as an effect of rain.
- **Zone load:** some shifts show 50 or more orders for one driver. Days off are not planned around demand, and overload does not make orders late in the simulation.
- **Cost:** differences between zones are random, because trip distance is generated without regard to the zone.
- **First weeks:** `v_zone_vs_normal` compares against fewer than 4 weeks at the start; see `weeks_compared`.
