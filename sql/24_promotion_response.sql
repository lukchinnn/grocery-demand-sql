-- =====================================================================
-- 24 | Which families respond most to promotions?
-- Technique: CASE WHEN onpromotion > 0 + AVG
-- =====================================================================
-- 1) Split rows into "promo" / "no promo" with CASE WHEN onpromotion > 0
-- 2) AVG(sales) per group per family, then lift = promo / no promo
-- Excluded because they would distort the result:
--   * before 2014-04-01 onpromotion is always 0 (not collected yet) -> not a real "no promotion"
--   * the period before a store opened (zero sales) -> drags the no-promo average down
--   * families with fewer than 1,000 promo rows: the average is unreliable
-- Caution: this is correlation, not causation; stores may run promotions when sales are already high

WITH promo_start AS (
    SELECT min(date) AS d FROM sales WHERE onpromotion > 0
),
opened AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM sales WHERE sales > 0
    GROUP BY store_nbr
),
s AS (
    SELECT sa.family,
           sa.sales,
           CASE WHEN sa.onpromotion > 0 THEN 'promo' ELSE 'no_promo' END AS promo_flag
    FROM sales sa
    JOIN opened o USING (store_nbr)
    WHERE sa.date >= (SELECT d FROM promo_start)
      AND sa.date >= o.first_sale_date
)
SELECT family,
       count(*) FILTER (WHERE promo_flag = 'promo')                      AS promo_rows,
       round(avg(sales) FILTER (WHERE promo_flag = 'no_promo')::numeric, 1) AS avg_sales_no_promo,
       round(avg(sales) FILTER (WHERE promo_flag = 'promo')::numeric, 1)    AS avg_sales_promo,
       round((avg(sales) FILTER (WHERE promo_flag = 'promo')
            / NULLIF(avg(sales) FILTER (WHERE promo_flag = 'no_promo'), 0))::numeric, 2) AS lift
FROM s
GROUP BY family
HAVING count(*) FILTER (WHERE promo_flag = 'promo') >= 1000
ORDER BY lift DESC NULLS LAST;
