-- =====================================================================
-- 25 | Top 3 fastest-growing stores in each cluster
-- Technique: CTE + ROW_NUMBER() OVER (PARTITION BY cluster ...)
-- =====================================================================
-- "Growth" = full-year 2016 sales vs. full-year 2014 sales (both complete years)
-- 1) CTE yearly   : total per store per year (conditional aggregation for 2014 / 2016)
-- 2) Keep only stores open before 2014-01-01, otherwise new stores show growth in the thousands of % from a near-zero base
-- 3) ROW_NUMBER() OVER (PARTITION BY cluster ORDER BY growth DESC) ranks within each cluster
--    then keep rank <= 3   (ROW_NUMBER never ties; use RANK if equal growth should share a rank)
-- Note: clusters with fewer than 3 stores return fewer than 3 rows

WITH opened AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM sales WHERE sales > 0
    GROUP BY store_nbr
),
yearly AS (
    SELECT store_nbr,
           sum(sales) FILTER (WHERE date >= '2014-01-01' AND date < '2015-01-01') AS sales_2014,
           sum(sales) FILTER (WHERE date >= '2016-01-01' AND date < '2017-01-01') AS sales_2016
    FROM sales
    GROUP BY store_nbr
),
growth AS (
    SELECT st.cluster,
           y.store_nbr,
           st.city,
           st.type,
           y.sales_2014,
           y.sales_2016,
           y.sales_2016 / y.sales_2014 - 1 AS growth
    FROM yearly y
    JOIN stores st USING (store_nbr)
    JOIN opened o  USING (store_nbr)
    WHERE o.first_sale_date < '2014-01-01'
),
ranked AS (
    SELECT g.*,
           row_number() OVER (PARTITION BY cluster ORDER BY growth DESC) AS rank_in_cluster,
           count(*)     OVER (PARTITION BY cluster)                      AS stores_in_cluster
    FROM growth g
)
SELECT cluster,
       rank_in_cluster,
       store_nbr,
       city,
       type,
       round(sales_2014::numeric, 0)           AS sales_2014,
       round(sales_2016::numeric, 0)           AS sales_2016,
       round((100 * growth)::numeric, 1)       AS growth_pct,
       stores_in_cluster
FROM ranked
WHERE rank_in_cluster <= 3
ORDER BY cluster, rank_in_cluster;
