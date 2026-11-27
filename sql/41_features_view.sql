-- =====================================================================
-- 41 | VIEW features สำหรับโมเดลพยากรณ์ยอดขาย
-- =====================================================================
-- ระยะทำนาย (horizon) = 16 วัน -> ทุก feature ที่มาจากยอดขายต้องย้อนหลังอย่างน้อย 16 วัน
-- ตอนทำนายวันที่ 16 ข้างหน้า เรารู้ยอดขายล่าสุดแค่วันสุดท้ายของ train เท่านั้น
-- (lag_1 ใช้ไม่ได้ เพราะยอดของเมื่อวานยังไม่เกิดขึ้นจริงในอนาคต)
--
-- ต่างจากตัวอย่างในบทเรียน 3 จุด:
-- 1) สร้าง "ตาราง grid ครบทุกวัน" (ปฏิทิน x สาขา x หมวด) ก่อนแล้วค่อย LAG
--    LAG(sales, 16) นับเป็น "แถว" ไม่ใช่ "วัน" ข้อมูลขาดวันที่ 25 ธ.ค. ทุกปี
--    ถ้า LAG บน sales ตรง ๆ ช่วงปลายธันวาฯ-ต้นมกราฯ lag_16 จะกลายเป็น 17 วันจริง
--    พอเติมแถว 25 ธ.ค. (sales = NULL) ลงไป 1 แถว = 1 วันพอดี
-- 2) รวมแถว test (2017-08-16 .. 08-31, sales = NULL) ไว้ด้วย เพื่อให้แถว test มี lag จาก train
-- 3) เพิ่ม flag วันหยุด (จัดการ transferred ตามกติกา Kaggle), ราคาน้ำมัน forward-fill,
--    และ is_open (FALSE = ช่วงก่อนสาขาเปิด ไม่ควรใช้เทรน)
-- =====================================================================

DROP VIEW IF EXISTS features;

CREATE VIEW features AS
WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series('2013-01-01'::date, '2017-08-31'::date, interval '1 day') AS d
),
series AS (                                    -- 54 สาขา x 33 หมวด = 1,782 series
    SELECT st.store_nbr, f.family
    FROM stores st
    CROSS JOIN (SELECT DISTINCT family FROM sales) f
),
grid AS (
    SELECT se.store_nbr, se.family, c.date,
           s.id AS train_id,
           t.id AS test_id,
           s.sales,                                            -- NULL = 25 ธ.ค. หรือแถว test
           COALESCE(s.onpromotion, t.onpromotion, 0) AS onpromotion
    FROM series se
    CROSS JOIN calendar c
    LEFT JOIN sales s ON s.store_nbr = se.store_nbr AND s.family = se.family AND s.date = c.date
    LEFT JOIN test  t ON t.store_nbr = se.store_nbr AND t.family = se.family AND t.date = c.date
),
oil_filled AS (                                 -- forward-fill แบบเดียวกับ 26_oil_vs_sales.sql
    SELECT date, max(dcoilwtico) OVER (PARTITION BY grp) AS oil_price
    FROM (SELECT c.date, o.dcoilwtico,
                 count(o.dcoilwtico) OVER (ORDER BY c.date) AS grp
          FROM calendar c LEFT JOIN oil o USING (date)) x
),
holiday AS (                                    -- วันหยุดจริง: ตัด transferred, Work Day, Event
    SELECT DISTINCT date, locale, locale_name
    FROM holidays_events
    WHERE type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
),
opened AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM sales WHERE sales > 0
    GROUP BY store_nbr
)
SELECT g.store_nbr,
       g.family,
       g.date,
       g.train_id,
       g.test_id,
       g.sales,
       g.onpromotion,
       EXTRACT(DOW FROM g.date)::int AS dow,
       EXTRACT(DAY FROM g.date)::int AS day_of_month,          -- วันเงินเดือนออก 15 / สิ้นเดือน
       LAG(g.sales, 16) OVER w AS lag_16,
       LAG(g.sales, 21) OVER w AS lag_21,
       LAG(g.sales, 28) OVER w AS lag_28,
       AVG(g.sales) OVER (w ROWS BETWEEN 43 PRECEDING AND 16 PRECEDING) AS mean_16_43,
       EXISTS (SELECT 1 FROM holiday h
               WHERE h.date = g.date AND h.locale = 'National')              AS is_national_holiday,
       EXISTS (SELECT 1 FROM holiday h
               WHERE h.date = g.date
                 AND ((h.locale = 'Regional' AND h.locale_name = st.state)
                   OR (h.locale = 'Local'    AND h.locale_name = st.city)))  AS is_local_holiday,
       o.oil_price,
       st.type    AS store_type,
       st.cluster,
       g.date >= op.first_sale_date AS is_open
FROM grid g
JOIN stores st      USING (store_nbr)
JOIN opened op      USING (store_nbr)
LEFT JOIN oil_filled o USING (date)
WINDOW w AS (PARTITION BY g.store_nbr, g.family ORDER BY g.date);
