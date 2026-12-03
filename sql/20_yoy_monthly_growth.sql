-- =====================================================================
-- 20 | Monthly sales growth vs. the same month last year (YoY)
-- Technique: DATE_TRUNC + LAG(..., 12)
-- =====================================================================
-- 1) DATE_TRUNC('month', date) maps every day to the 1st of its month, then SUM gives monthly sales
-- 2) LAG(total_sales, 12) takes the row 12 rows earlier = the same month last year
--    This works because no month is missing (checked in 10_quality_checks.sql)
-- 3) The last month (2017-08) has only 15 days, so it is flagged is_partial. Do not compare it directly
-- Notes:
--   * Part of the growth comes from stores opening during the period (see 10_quality_checks check 3)
--   * From 2014 to mid-2015 several families (PRODUCE, BEVERAGES, HOME CARE, ...) have unrecorded sales in some months,
--     so YoY in 2014-2016 swings by +80% / -20%, which is not real growth (see 10_quality_checks check 6)

WITH monthly AS (
    SELECT date_trunc('month', date)::date AS month,
           sum(sales)                      AS total_sales,
           count(DISTINCT date)            AS days_in_data
    FROM sales
    GROUP BY 1
)
SELECT month,
       round(total_sales::numeric, 0)                                AS total_sales,
       round(lag(total_sales, 12) OVER (ORDER BY month)::numeric, 0) AS same_month_last_year,
       round((100.0 * (total_sales / lag(total_sales, 12) OVER (ORDER BY month) - 1))::numeric, 1)
                                                                     AS yoy_growth_pct,
       days_in_data < extract(day FROM (month + interval '1 month - 1 day')) - 1  -- -1 allows for 25 Dec, which has no data
                                                                     AS is_partial
FROM monthly
ORDER BY month;
