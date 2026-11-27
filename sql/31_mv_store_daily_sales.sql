-- =====================================================================
-- 31 | MATERIALIZED VIEW: ยอดขายรายวันต่อสาขา
-- =====================================================================
-- query วิเคราะห์ส่วนใหญ่ (22, 25, 10 ข้อ 3, ...) เริ่มจาก "รวม 33 หมวดเป็น 1 แถวต่อสาขาต่อวัน"
-- ซึ่งต้องอ่าน sales 3 ล้านแถวทุกครั้ง MATERIALIZED VIEW คำนวณผลนี้เก็บไว้เป็นตารางจริงครั้งเดียว
-- เหลือ ~90,000 แถว (54 สาขา x ~1,684 วัน) เล็กกว่า ~33 เท่า
--
-- ข้อแลกเปลี่ยน: ข้อมูลไม่อัปเดตเอง ต้องสั่ง REFRESH หลังโหลดข้อมูลใหม่
--   REFRESH MATERIALIZED VIEW CONCURRENTLY mv_store_daily_sales;
--   (CONCURRENTLY ไม่ล็อกการอ่านระหว่าง refresh แต่ต้องมี UNIQUE index ด้านล่าง)

DROP MATERIALIZED VIEW IF EXISTS mv_store_daily_sales;

CREATE MATERIALIZED VIEW mv_store_daily_sales AS
SELECT s.store_nbr,
       s.date,
       sum(s.sales)                       AS total_sales,
       sum(s.onpromotion)                 AS items_on_promotion,
       count(*) FILTER (WHERE s.sales > 0) AS families_with_sales,
       s.date >= o.first_sale_date        AS is_open              -- FALSE = ช่วงก่อนสาขาเปิด (ดู 10_quality_checks ข้อ 3)
FROM sales s
JOIN (SELECT store_nbr, min(date) AS first_sale_date
      FROM sales WHERE sales > 0
      GROUP BY store_nbr) o USING (store_nbr)
GROUP BY s.store_nbr, s.date, o.first_sale_date;

CREATE UNIQUE INDEX idx_mv_store_daily_sales ON mv_store_daily_sales (store_nbr, date);
ANALYZE mv_store_daily_sales;

-- ตัวอย่าง: 22_weekday_by_store_type เขียนใหม่ให้อ่านจาก MV (ผลเหมือนเดิม)
-- SELECT st.type,
--        round((avg(total_sales) FILTER (WHERE extract(dow FROM date) = 0) / avg(total_sales))::numeric, 2) AS sun, ...
-- FROM mv_store_daily_sales m JOIN stores st USING (store_nbr)
-- WHERE m.is_open
-- GROUP BY ROLLUP (st.type);
