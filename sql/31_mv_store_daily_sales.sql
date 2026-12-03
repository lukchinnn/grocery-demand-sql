-- =====================================================================
-- 31 | MATERIALIZED VIEW: daily sales per store
-- =====================================================================
-- Most analysis queries (22, 25, 10 check 3, ...) start by "collapsing 33 families into one row per store per day",
-- which reads 3 million sales rows every time. The materialized view stores that result once as a real table:
-- ~90,000 rows (54 stores x ~1,684 days), ~33x smaller
--
-- Trade-off: it does not update itself; REFRESH it after loading new data
--   REFRESH MATERIALIZED VIEW CONCURRENTLY mv_store_daily_sales;
--   (CONCURRENTLY does not block reads during the refresh, but needs the UNIQUE index below)

DROP MATERIALIZED VIEW IF EXISTS mv_store_daily_sales;

CREATE MATERIALIZED VIEW mv_store_daily_sales AS
SELECT s.store_nbr,
       s.date,
       sum(s.sales)                       AS total_sales,
       sum(s.onpromotion)                 AS items_on_promotion,
       count(*) FILTER (WHERE s.sales > 0) AS families_with_sales,
       s.date >= o.first_sale_date        AS is_open              -- FALSE = before the store opened (see 10_quality_checks check 3)
FROM sales s
JOIN (SELECT store_nbr, min(date) AS first_sale_date
      FROM sales WHERE sales > 0
      GROUP BY store_nbr) o USING (store_nbr)
GROUP BY s.store_nbr, s.date, o.first_sale_date;

CREATE UNIQUE INDEX idx_mv_store_daily_sales ON mv_store_daily_sales (store_nbr, date);
ANALYZE mv_store_daily_sales;

-- Example: 22_weekday_by_store_type rewritten to read from the MV (same result)
-- SELECT st.type,
--        round((avg(total_sales) FILTER (WHERE extract(dow FROM date) = 0) / avg(total_sales))::numeric, 2) AS sun, ...
-- FROM mv_store_daily_sales m JOIN stores st USING (store_nbr)
-- WHERE m.is_open
-- GROUP BY ROLLUP (st.type);
