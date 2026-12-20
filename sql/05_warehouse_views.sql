-- Reporting views: one definition per KPI (docs/requirements.md, section 2).
-- Dates are Vietnam local dates of delivery. Counts are included so that rates
-- can be re-aggregated correctly; never average the rates themselves.

-- KPI-1 to KPI-5 per zone and day (BQ-OPS-1, BQ-MGT-2)
CREATE OR REPLACE VIEW warehouse.v_zone_daily AS
SELECT t.date, z.zone_id, z.zone_name,
       COUNT(*) AS deliveries,
       COUNT(*) FILTER (WHERE f.is_on_time) AS on_time_deliveries,
       COUNT(*) FILTER (WHERE f.is_otif) AS otif_deliveries,
       ROUND(100.0 * COUNT(*) FILTER (WHERE f.is_on_time) / COUNT(*), 2) AS on_time_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE f.is_otif) / COUNT(*), 2) AS otif_pct,
       ROUND(AVG(f.delay_minutes) FILTER (WHERE NOT f.is_on_time), 1) AS avg_delay_minutes,
       ROUND(AVG(f.distance_km), 2) AS avg_distance_km,
       SUM(f.delivery_cost) AS total_cost,
       ROUND(AVG(f.delivery_cost)) AS cost_per_delivery
FROM warehouse.fact_delivery f
JOIN warehouse.dim_time t USING (time_key)
JOIN warehouse.dim_zone z USING (zone_id)
GROUP BY t.date, z.zone_id, z.zone_name;

-- Each zone and day against the same weekday in the previous 4 weeks (BQ-OPS-2)
CREATE OR REPLACE VIEW warehouse.v_zone_vs_normal AS
SELECT cur.date, cur.zone_id, cur.zone_name, cur.deliveries, cur.on_time_pct,
       ROUND(100.0 * SUM(prev.on_time_deliveries) / SUM(prev.deliveries), 2) AS normal_on_time_pct,
       ROUND(cur.on_time_pct - 100.0 * SUM(prev.on_time_deliveries) / SUM(prev.deliveries), 2) AS difference_points,
       COUNT(*) AS weeks_compared
FROM warehouse.v_zone_daily cur
JOIN warehouse.v_zone_daily prev
  ON prev.zone_id = cur.zone_id
 AND prev.date IN (cur.date - 7, cur.date - 14, cur.date - 21, cur.date - 28)
GROUP BY cur.date, cur.zone_id, cur.zone_name, cur.deliveries, cur.on_time_pct;

-- System-wide weekly trend (BQ-MGT-1, BQ-MGT-3, BQ-FIN-4). Check days_with_data for partial weeks.
CREATE OR REPLACE VIEW warehouse.v_weekly AS
SELECT t.week_start,
       COUNT(DISTINCT t.date) AS days_with_data,
       COUNT(*) AS deliveries,
       ROUND(100.0 * COUNT(*) FILTER (WHERE f.is_on_time) / COUNT(*), 2) AS on_time_pct,
       ROUND(100.0 * COUNT(*) FILTER (WHERE f.is_otif) / COUNT(*), 2) AS otif_pct,
       ROUND(AVG(f.distance_km), 2) AS avg_distance_km,
       ROUND(AVG(f.delivery_cost)) AS cost_per_delivery
FROM warehouse.fact_delivery f
JOIN warehouse.dim_time t USING (time_key)
GROUP BY t.week_start;

-- Monthly cost per zone against the city average (BQ-FIN-1, BQ-FIN-2, BQ-FIN-3)
CREATE OR REPLACE VIEW warehouse.v_zone_cost_monthly AS
SELECT month_start, zone_id, zone_name, deliveries, avg_distance_km,
       ROUND(cost_per_delivery) AS cost_per_delivery,
       ROUND(city_cost_per_delivery) AS city_cost_per_delivery,
       ROUND(100 * (cost_per_delivery / city_cost_per_delivery - 1), 2) AS pct_vs_city
FROM (
    SELECT t.month_start, z.zone_id, z.zone_name,
           COUNT(*) AS deliveries,
           ROUND(AVG(f.distance_km), 2) AS avg_distance_km,
           AVG(f.delivery_cost) AS cost_per_delivery,
           SUM(SUM(f.delivery_cost)) OVER (PARTITION BY t.month_start)
               / SUM(COUNT(*)) OVER (PARTITION BY t.month_start) AS city_cost_per_delivery
    FROM warehouse.fact_delivery f
    JOIN warehouse.dim_time t USING (time_key)
    JOIN warehouse.dim_zone z USING (zone_id)
    GROUP BY t.month_start, z.zone_id, z.zone_name
) m;

-- KPI-6 per driver and day (BQ-MGT-4). Deliveries without a known driver are excluded.
CREATE OR REPLACE VIEW warehouse.v_driver_daily AS
SELECT t.date, d.driver_id, d.driver_name,
       COUNT(*) AS deliveries,
       COUNT(*) FILTER (WHERE f.is_on_time) AS on_time_deliveries,
       ROUND(100.0 * COUNT(*) FILTER (WHERE f.is_on_time) / COUNT(*), 2) AS on_time_pct
FROM warehouse.fact_delivery f
JOIN warehouse.dim_time t USING (time_key)
JOIN warehouse.dim_driver d USING (driver_id)
WHERE d.driver_id <> -1
GROUP BY t.date, d.driver_id, d.driver_name;

-- Late rate by weather (BQ-OPS-4)
CREATE OR REPLACE VIEW warehouse.v_weather_impact AS
SELECT z.zone_id, z.zone_name, w.is_bad_weather,
       COUNT(*) AS deliveries,
       COUNT(*) FILTER (WHERE NOT f.is_on_time) AS late_deliveries,
       ROUND(100.0 * COUNT(*) FILTER (WHERE NOT f.is_on_time) / COUNT(*), 2) AS late_pct
FROM warehouse.fact_delivery f
JOIN warehouse.dim_weather w USING (weather_key)
JOIN warehouse.dim_zone z ON z.zone_id = f.zone_id
GROUP BY z.zone_id, z.zone_name, w.is_bad_weather;

-- One delivery with its context, to answer a complaint (BQ-CS-2, BQ-CS-3, BQ-CS-4)
CREATE OR REPLACE VIEW warehouse.v_delivery_details AS
SELECT f.order_id, t.date, z.zone_name, d.driver_name,
       f.promised_time AT TIME ZONE 'Asia/Ho_Chi_Minh' AS promised_time_local,
       f.delivered_time AT TIME ZONE 'Asia/Ho_Chi_Minh' AS delivered_time_local,
       f.is_on_time, f.is_otif, f.delay_minutes,
       w.condition AS weather, w.precipitation_mm, w.is_bad_weather,
       zd.on_time_pct AS zone_on_time_pct_that_day
FROM warehouse.fact_delivery f
JOIN warehouse.dim_time t USING (time_key)
JOIN warehouse.dim_zone z USING (zone_id)
JOIN warehouse.dim_driver d USING (driver_id)
JOIN warehouse.dim_weather w USING (weather_key)
JOIN warehouse.v_zone_daily zd ON zd.zone_id = f.zone_id AND zd.date = t.date;

-- KPI-8: open orders past their promised time (BQ-CS-1). "Now" is the latest change
-- in the data, because the simulated orders lie in the past.
CREATE OR REPLACE VIEW warehouse.v_late_open_orders AS
SELECT z.zone_id, z.zone_name,
       COUNT(*) AS open_orders,
       COUNT(*) FILTER (WHERE o.promised_time < n.as_of) AS late_open_orders,
       n.as_of AT TIME ZONE 'Asia/Ho_Chi_Minh' AS as_of_local
FROM staging.orders o
JOIN warehouse.dim_zone z USING (zone_id)
CROSS JOIN (SELECT MAX(updated_at) AS as_of FROM staging.orders) n
WHERE o.status IN ('CREATED', 'ASSIGNED', 'PICKED_UP', 'IN_TRANSIT')
GROUP BY z.zone_id, z.zone_name, n.as_of;
