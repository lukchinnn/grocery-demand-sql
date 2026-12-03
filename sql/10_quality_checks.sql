-- =====================================================================
-- 10_quality_checks.sql
-- Every query in this file answers one question: can this data be trusted?
-- Run:  docker compose exec -T db psql -U grocery -d grocery -f /sql/10_quality_checks.sql
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. Row count and date range of each table
--    Trustworthy if: all tables cover the same period and row counts match the CSV files
--    (rows > distinct_rows means duplicate rows, e.g. COPY was run twice;
--     sales is compared on (date, store_nbr, family), because its id is always unique)
-- ---------------------------------------------------------------------
\echo '== 1. row count & date range =='
SELECT 'sales' AS table_name, count(*) AS rows,
       (SELECT count(*) FROM (SELECT DISTINCT date, store_nbr, family FROM sales) d) AS distinct_rows,
       min(date) AS first_date, max(date) AS last_date
FROM sales
UNION ALL
SELECT 'transactions', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM transactions) d),
       min(date), max(date)
FROM transactions
UNION ALL
SELECT 'oil', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM oil) d),
       min(date), max(date)
FROM oil
UNION ALL
SELECT 'holidays_events', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM holidays_events) d),
       min(date), max(date)
FROM holidays_events
UNION ALL
SELECT 'stores', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM stores) d),
       NULL, NULL                                   -- stores has no date column
FROM stores
ORDER BY table_name;


-- ---------------------------------------------------------------------
-- 2. Missing dates in sales
--    Build a complete calendar with generate_series, then LEFT JOIN sales
--    Dates with no match (s.date IS NULL) have no data at all
-- ---------------------------------------------------------------------
\echo '== 2a. dates with no sales rows at all =='
WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series(
        (SELECT min(date) FROM sales),
        (SELECT max(date) FROM sales),
        interval '1 day'
    ) AS d
),
sales_days AS (
    SELECT DISTINCT date FROM sales
)
SELECT c.date, to_char(c.date, 'Dy') AS weekday
FROM calendar c
LEFT JOIN sales_days s ON s.date = c.date
WHERE s.date IS NULL
ORDER BY c.date;

\echo '== 2b. Christmas (25 Dec) each year =='
WITH christmas AS (
    SELECT make_date(y, 12, 25) AS date
    FROM generate_series(
        extract(year FROM (SELECT min(date) FROM sales))::int,
        extract(year FROM (SELECT max(date) FROM sales))::int
    ) AS y
)
SELECT c.date,
       count(s.id)                 AS sales_rows,     -- 0 = no data
       count(s.id) > 0             AS has_data
FROM christmas c
LEFT JOIN sales s ON s.date = c.date
WHERE c.date <= (SELECT max(date) FROM sales)         -- the last year ends before December
GROUP BY c.date
ORDER BY c.date;


-- ---------------------------------------------------------------------
-- 3. Stores that opened late
--    Total all families per store per day -> find the first day with total > 0
--    If that day is months after the dataset starts, everything before it is 0
--    (the store was not open yet, not "sold nothing"). Exclude this period before training
-- ---------------------------------------------------------------------
\echo '== 3. stores with a long all-zero period at the start =='
WITH daily_store AS (
    SELECT store_nbr, date, sum(sales) AS total_sales
    FROM sales
    GROUP BY store_nbr, date
),
first_sale AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM daily_store
    WHERE total_sales > 0
    GROUP BY store_nbr
)
SELECT f.store_nbr,
       st.city,
       (SELECT min(date) FROM sales)                         AS dataset_start,
       f.first_sale_date,
       f.first_sale_date - (SELECT min(date) FROM sales)     AS zero_days,
       round((f.first_sale_date - (SELECT min(date) FROM sales)) / 30.0, 1) AS zero_months
FROM first_sale f
JOIN stores st USING (store_nbr)
WHERE f.first_sale_date - (SELECT min(date) FROM sales) > 60   -- zeros for more than ~2 months
ORDER BY zero_days DESC;


-- ---------------------------------------------------------------------
-- 4. Missing oil prices
--    Two kinds:
--      (a) the row exists but dcoilwtico is NULL
--      (b) no row at all  -> build a calendar and LEFT JOIN to find missing dates
--    Most of (b) are weekends (oil market closed), so count weekdays and weekends separately
-- ---------------------------------------------------------------------
\echo '== 4. missing oil prices =='
WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series(
        (SELECT min(date) FROM oil),
        (SELECT max(date) FROM oil),
        interval '1 day'
    ) AS d
),
status AS (
    SELECT c.date,
           CASE
               WHEN o.date IS NULL       THEN 'no_row'
               WHEN o.dcoilwtico IS NULL THEN 'null_price'
               ELSE 'ok'
           END AS status,
           extract(isodow FROM c.date) IN (6, 7) AS is_weekend
    FROM calendar c
    LEFT JOIN oil o ON o.date = c.date
)
SELECT status,
       count(*)                                 AS days,
       count(*) FILTER (WHERE is_weekend)       AS weekend_days,
       count(*) FILTER (WHERE NOT is_weekend)   AS weekday_days
FROM status
GROUP BY status
ORDER BY status;


-- ---------------------------------------------------------------------
-- 5. Negative sales / implausible onpromotion
--    5a: impossible values -> sales < 0, onpromotion < 0
--    5b: onpromotion = number of items on promotion in the family. Compare the max with p99 per family
--        max many times above p99 = an outlier worth checking
--    5c: on promotion but zero sales (not always wrong, but a high share may mean bad promotion data)
-- ---------------------------------------------------------------------
\echo '== 5a. impossible values =='
SELECT count(*) FILTER (WHERE sales < 0)        AS negative_sales,
       count(*) FILTER (WHERE onpromotion < 0)  AS negative_onpromotion,
       min(sales)                               AS min_sales,
       min(onpromotion)                         AS min_onpromotion
FROM sales;

\echo '== 5b. onpromotion outliers per family (max vs p99) =='
SELECT family,
       percentile_cont(0.99) WITHIN GROUP (ORDER BY onpromotion) AS p99_onpromotion,
       max(onpromotion)                                          AS max_onpromotion,
       round((max(onpromotion)
              / NULLIF(percentile_cont(0.99) WITHIN GROUP (ORDER BY onpromotion), 0))::numeric, 1)
                                                                 AS max_over_p99
FROM sales
GROUP BY family
ORDER BY max_over_p99 DESC NULLS LAST
LIMIT 10;

\echo '== 5c. on promotion but zero sales =='
SELECT count(*)                                                    AS promo_rows,
       count(*) FILTER (WHERE sales = 0)                           AS promo_zero_sales,
       round(100.0 * count(*) FILTER (WHERE sales = 0) / count(*), 2) AS pct
FROM sales
WHERE onpromotion > 0;


-- ---------------------------------------------------------------------
-- 6. Families with long nationwide "unrecorded" periods
--    Total sales per family per day across all stores. If all 54 stores are 0 after the family has sold before,
--    it is almost impossible that nobody bought anything -> likely unrecorded (missing), not real zero sales
--    1 Jan is excluded (most stores really are closed)
--    Impact: YoY for 2014-2015 in 20_yoy_monthly_growth.sql swings abnormally because of this
-- ---------------------------------------------------------------------
\echo '== 6. families with nationwide zero-sales days (likely unrecorded) =='
WITH family_day AS (
    SELECT family, date, sum(sales) AS total_sales
    FROM sales
    GROUP BY family, date
),
first_sale AS (
    SELECT family, min(date) AS first_sale_date
    FROM family_day WHERE total_sales > 0
    GROUP BY family
)
SELECT fd.family,
       count(*)     AS zero_days,
       min(fd.date) AS first_zero_day,
       max(fd.date) AS last_zero_day
FROM family_day fd
JOIN first_sale f USING (family)
WHERE fd.total_sales = 0
  AND fd.date > f.first_sale_date
  AND NOT (extract(month FROM fd.date) = 1 AND extract(day FROM fd.date) = 1)
GROUP BY fd.family
HAVING count(*) > 7
ORDER BY zero_days DESC;
