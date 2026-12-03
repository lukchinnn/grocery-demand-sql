-- =====================================================================
-- 26 | Is the oil price related to sales?
-- Technique: forward-fill in SQL + CORR()
-- =====================================================================
-- Problem: oil has no weekend rows (486 days) and 43 more days with a NULL price (see 10_quality_checks check 4)
--
-- Forward-fill in 3 steps:
-- 1) generate_series builds a complete calendar, then LEFT JOIN oil -> days without a row also become NULL
-- 2) COUNT(dcoilwtico) OVER (ORDER BY date) is a running count of non-NULL values
--    It only increases on days with a price -> following NULL days share the group number of the last priced day
-- 3) MAX(dcoilwtico) OVER (PARTITION BY grp): each group has one price -> spread it to the whole group
-- (PostgreSQL does not support IGNORE NULLS in LAST_VALUE, hence this technique)
-- The first day, 2013-01-01, is NULL with nothing before it to fill from, so it stays NULL (CORR skips NULL rows)
--
-- CORR(x, y) = Pearson correlation, -1 to 1
-- Caution: both oil price and sales trend (oil fell in 2014, sales grew steadily)
-- so the correlation of levels can be strongly negative without a real relationship (spurious correlation).
-- The correlation of month-over-month changes is computed too, which removes the trend

WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series('2013-01-01'::date, '2017-08-15'::date, interval '1 day') AS d
),
oil_raw AS (
    SELECT c.date,
           o.dcoilwtico,
           count(o.dcoilwtico) OVER (ORDER BY c.date) AS grp
    FROM calendar c
    LEFT JOIN oil o ON o.date = c.date
),
oil_filled AS (
    SELECT date,
           max(dcoilwtico) OVER (PARTITION BY grp) AS oil_price
    FROM oil_raw
),
daily AS (
    SELECT s.date, sum(s.sales) AS total_sales, f.oil_price
    FROM sales s
    JOIN oil_filled f USING (date)
    GROUP BY s.date, f.oil_price
),
monthly AS (
    SELECT date_trunc('month', date) AS month,
           avg(total_sales) AS avg_daily_sales,
           avg(oil_price)   AS avg_oil
    FROM daily
    GROUP BY 1
),
monthly_change AS (
    SELECT avg_daily_sales / lag(avg_daily_sales) OVER (ORDER BY month) - 1 AS sales_chg,
           avg_oil         / lag(avg_oil)         OVER (ORDER BY month) - 1 AS oil_chg
    FROM monthly
)
SELECT 'daily level'            AS measure, round(corr(oil_price, total_sales)::numeric, 3) AS correlation,
       count(oil_price)         AS n
FROM daily
UNION ALL
SELECT 'monthly level',          round(corr(avg_oil, avg_daily_sales)::numeric, 3), count(*) FROM monthly
UNION ALL
SELECT 'monthly % change',       round(corr(oil_chg, sales_chg)::numeric, 3), count(oil_chg) FROM monthly_change;
