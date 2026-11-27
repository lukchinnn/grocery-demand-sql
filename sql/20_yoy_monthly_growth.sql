-- =====================================================================
-- 20 | ยอดขายรายเดือนโตขึ้นกี่ % เทียบกับปีก่อน (YoY)
-- เทคนิค: DATE_TRUNC + LAG(..., 12)
-- =====================================================================
-- 1) DATE_TRUNC('month', date) ปัดทุกวันให้เป็นวันที่ 1 ของเดือน แล้ว SUM ได้ยอดรายเดือน
-- 2) LAG(total_sales, 12) ดึงยอดของแถวที่อยู่ก่อนหน้า 12 แถว = เดือนเดียวกันของปีก่อน
--    ใช้ได้เพราะข้อมูลมีครบทุกเดือนไม่ขาด (เช็กแล้วใน 10_quality_checks.sql)
-- 3) เดือนล่าสุด (2017-08) มีข้อมูลแค่ 15 วัน จึงทำเครื่องหมาย is_partial ไว้ อย่าเอาไปเทียบตรง ๆ
-- หมายเหตุ:
--   * ยอดรวมโตส่วนหนึ่งเพราะมีสาขาเปิดใหม่ระหว่างทาง (ดู 10_quality_checks ข้อ 3)
--   * ปี 2014 - กลางปี 2015 หลายหมวด (PRODUCE, BEVERAGES, HOME CARE ฯลฯ) ไม่ได้บันทึกยอดบางเดือน
--     ทำให้ YoY ช่วง 2014-2016 แกว่ง +80% / -20% ซึ่งไม่ใช่การเติบโตจริง (ดู 10_quality_checks ข้อ 6)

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
       days_in_data < extract(day FROM (month + interval '1 month - 1 day')) - 1  -- -1 เผื่อ 25 ธ.ค. ที่ไม่มีข้อมูล
                                                                     AS is_partial
FROM monthly
ORDER BY month;
