-- =====================================================================
-- 21 | How many product families make up 80% of sales (Pareto)
-- Technique: cumulative share SUM() OVER (ORDER BY ...) / SUM() OVER ()
-- =====================================================================
-- 1) Total sales per family
-- 2) SUM(family_sales) OVER ()                 = grand total (empty window = all rows)
--    SUM(family_sales) OVER (ORDER BY ... DESC) = running total from the best-selling family down
-- 3) cumulative_pct = running / total. A family is in the top 80% if the running total BEFORE it is still below 80%
--    (using the previous running total includes the family that crosses 80%)
-- ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW accumulates row by row even when totals tie

WITH by_family AS (
    SELECT family, sum(sales) AS family_sales
    FROM sales
    GROUP BY family
),
ranked AS (
    SELECT family,
           family_sales,
           row_number() OVER (ORDER BY family_sales DESC)                       AS rank,
           family_sales / sum(family_sales) OVER ()                             AS share,
           sum(family_sales) OVER (ORDER BY family_sales DESC
                                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
             / sum(family_sales) OVER ()                                        AS cumulative_share
    FROM by_family
)
SELECT rank,
       family,
       round(family_sales::numeric, 0)            AS family_sales,
       round((100 * share)::numeric, 2)           AS share_pct,
       round((100 * cumulative_share)::numeric, 2) AS cumulative_pct,
       (cumulative_share - share) < 0.80          AS in_top_80
FROM ranked
ORDER BY rank;

-- Single-number summary: how many families out of the total
WITH by_family AS (
    SELECT family, sum(sales) AS family_sales FROM sales GROUP BY family
),
cum AS (
    SELECT sum(family_sales) OVER (ORDER BY family_sales DESC
                                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
           / sum(family_sales) OVER () - family_sales / sum(family_sales) OVER () AS prev_cum
    FROM by_family
)
SELECT count(*) FILTER (WHERE prev_cum < 0.80) AS families_for_80pct,
       count(*)                                AS total_families
FROM cum;
