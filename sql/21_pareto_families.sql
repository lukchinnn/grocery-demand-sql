-- =====================================================================
-- 21 | กี่หมวดสินค้าทำยอดขาย 80% ของทั้งหมด (Pareto)
-- เทคนิค: สัดส่วนสะสม SUM() OVER (ORDER BY ...) / SUM() OVER ()
-- =====================================================================
-- 1) รวมยอดขายต่อหมวด
-- 2) SUM(family_sales) OVER ()                 = ยอดรวมทั้งหมด (window ว่าง = ทุกแถว)
--    SUM(family_sales) OVER (ORDER BY ... DESC) = ยอดสะสมจากหมวดที่ขายดีที่สุดลงมา
-- 3) cumulative_pct = สะสม / ทั้งหมด  หมวดที่ยังอยู่ใน 80% คือหมวดที่ "ก่อนหน้าตัวมัน" สะสมยังไม่ถึง 80%
--    (ใช้ cum ก่อนหน้า เพื่อรวมหมวดที่ทำให้ข้าม 80% เข้าไปด้วย)
-- ใช้ ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW เพื่อให้สะสมทีละแถวแม้ยอดเท่ากัน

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

-- สรุปเป็นตัวเลขเดียว: กี่หมวดจากทั้งหมด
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
