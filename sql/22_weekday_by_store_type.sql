-- =====================================================================
-- 22 | Which weekday sells most, and is it the same for every store type?
-- Technique: EXTRACT(DOW) + conditional aggregation
-- =====================================================================
-- 1) One row per store per day, excluding the period before each store opened (zero sales), which would drag averages down
-- 2) EXTRACT(DOW FROM date) gives 0=Sunday ... 6=Saturday
-- 3) Conditional aggregation: AVG(...) FILTER (WHERE dow = n) pivots 7 days into 7 columns
-- 4) Divide by the type's weekly average -> index (1.00 = average)
--    This compares the weekly pattern across types even though store sizes differ

WITH store_day AS (
    SELECT store_nbr, date, sum(sales) AS day_sales
    FROM sales
    GROUP BY store_nbr, date
),
opened AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM store_day WHERE day_sales > 0
    GROUP BY store_nbr
),
d AS (
    SELECT st.type AS store_type,
           extract(dow FROM sd.date)::int AS dow,
           sd.day_sales
    FROM store_day sd
    JOIN opened o  USING (store_nbr)
    JOIN stores st USING (store_nbr)
    WHERE sd.date >= o.first_sale_date
)
SELECT store_type,
       round((avg(day_sales) FILTER (WHERE dow = 1) / avg(day_sales))::numeric, 2) AS mon,
       round((avg(day_sales) FILTER (WHERE dow = 2) / avg(day_sales))::numeric, 2) AS tue,
       round((avg(day_sales) FILTER (WHERE dow = 3) / avg(day_sales))::numeric, 2) AS wed,
       round((avg(day_sales) FILTER (WHERE dow = 4) / avg(day_sales))::numeric, 2) AS thu,
       round((avg(day_sales) FILTER (WHERE dow = 5) / avg(day_sales))::numeric, 2) AS fri,
       round((avg(day_sales) FILTER (WHERE dow = 6) / avg(day_sales))::numeric, 2) AS sat,
       round((avg(day_sales) FILTER (WHERE dow = 0) / avg(day_sales))::numeric, 2) AS sun,
       round(avg(day_sales)::numeric, 0)                                            AS avg_daily_sales
FROM d
GROUP BY ROLLUP (store_type)          -- last row (store_type = NULL) = all types combined
ORDER BY store_type NULLS LAST;
