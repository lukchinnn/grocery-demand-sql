-- =====================================================================
-- 25 | Top 3 สาขาที่โตเร็วที่สุดของแต่ละ cluster
-- เทคนิค: CTE + ROW_NUMBER() OVER (PARTITION BY cluster ...)
-- =====================================================================
-- นิยาม "โต" = ยอดขายทั้งปี 2016 เทียบกับทั้งปี 2014 (ปีเต็มทั้งคู่)
-- 1) CTE yearly   : ยอดรวมต่อสาขาต่อปี (conditional aggregation แยก 2014 / 2016)
-- 2) กรองเฉพาะสาขาที่เปิดก่อน 2014-01-01 ไม่งั้นสาขาเปิดใหม่จะโตเป็นพัน % จากฐานเกือบ 0
-- 3) ROW_NUMBER() OVER (PARTITION BY cluster ORDER BY growth DESC) จัดอันดับแยกแต่ละ cluster
--    แล้วเลือก rank <= 3   (ROW_NUMBER ไม่มีอันดับซ้ำ ถ้าอยากให้คะแนนเท่ากันได้อันดับเดียวกันใช้ RANK)
-- หมายเหตุ: cluster ที่มีสาขาน้อยกว่า 3 แห่งจะได้น้อยกว่า 3 แถว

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
