-- =====================================================================
-- 22 | วันไหนในสัปดาห์ขายดีที่สุด และแต่ละประเภทสาขาเหมือนกันไหม
-- เทคนิค: EXTRACT(DOW) + conditional aggregation
-- =====================================================================
-- 1) รวมยอดเป็น 1 แถวต่อสาขาต่อวัน แล้วตัดช่วงก่อนสาขาเปิด (ยอด 0 ช่วงแรก) ออก ไม่งั้นค่าเฉลี่ยจะต่ำเกินจริง
-- 2) EXTRACT(DOW FROM date) ได้ 0=อาทิตย์ ... 6=เสาร์
-- 3) conditional aggregation: AVG(...) FILTER (WHERE dow = n) แตก 7 วันออกเป็น 7 คอลัมน์ (pivot)
-- 4) หารด้วยค่าเฉลี่ยทั้งสัปดาห์ของประเภทนั้น -> index (1.00 = เท่าค่าเฉลี่ย)
--    ทำให้เทียบ "รูปแบบ" ข้ามประเภทได้ แม้ขนาดสาขาต่างกัน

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
GROUP BY ROLLUP (store_type)          -- แถวสุดท้าย (store_type = NULL) = ทุกประเภทรวมกัน
ORDER BY store_type NULLS LAST;
