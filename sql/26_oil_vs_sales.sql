-- =====================================================================
-- 26 | ราคาน้ำมันสัมพันธ์กับยอดขายไหม
-- เทคนิค: forward-fill ใน SQL + CORR()
-- =====================================================================
-- ปัญหา: oil ไม่มีแถวเสาร์-อาทิตย์ (486 วัน) และมีราคา NULL อีก 43 วัน (ดู 10_quality_checks ข้อ 4)
--
-- forward-fill ทำ 3 ขั้น:
-- 1) generate_series สร้างปฏิทินครบทุกวัน แล้ว LEFT JOIN oil -> วันที่ไม่มีแถวจะได้ NULL เหมือนกัน
-- 2) COUNT(dcoilwtico) OVER (ORDER BY date) นับเฉพาะค่าที่ไม่ NULL แบบสะสม
--    ค่านี้จะเพิ่มขึ้นเฉพาะวันที่มีราคา -> วันที่ NULL ที่ตามหลังจะได้เลขกลุ่มเดียวกับวันที่มีราคาล่าสุด
-- 3) MAX(dcoilwtico) OVER (PARTITION BY grp) ในแต่ละกลุ่มมีราคาเดียว -> กระจายราคาให้ทั้งกลุ่ม
-- (PostgreSQL ไม่รองรับ IGNORE NULLS ใน LAST_VALUE จึงใช้เทคนิคนี้แทน)
-- วันแรก 2013-01-01 ราคาเป็น NULL และไม่มีวันก่อนหน้าให้เติม จึงยังเป็น NULL (CORR ข้ามแถว NULL ให้เอง)
--
-- CORR(x, y) = Pearson correlation  -1 ถึง 1
-- ข้อควรระวัง: ทั้งราคาน้ำมันและยอดขายมี trend (น้ำมันร่วงปี 2014, ยอดขายโตต่อเนื่อง)
-- ค่า corr ระดับ "ค่าจริง" จึงติดลบแรงได้โดยไม่ได้มีความสัมพันธ์จริง (spurious correlation)
-- จึงคำนวณ corr ของ "การเปลี่ยนแปลงเดือนต่อเดือน" ด้วย ซึ่งตัด trend ออกแล้ว

WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series('2013-01-01'::date, '2017-08-15'::date, interval '1 day') AS d
),
oil_raw AS (
    SELECT c.date,
           o.dcoilwtico,
           count(o.dcoilwtico) OVER (ORDER BY c.date) AS grp
    FROM calendar c
    LEFT JOIN oil o ON o.date = c.date
),
oil_filled AS (
    SELECT date,
           max(dcoilwtico) OVER (PARTITION BY grp) AS oil_price
    FROM oil_raw
),
daily AS (
    SELECT s.date, sum(s.sales) AS total_sales, f.oil_price
    FROM sales s
    JOIN oil_filled f USING (date)
    GROUP BY s.date, f.oil_price
),
monthly AS (
    SELECT date_trunc('month', date) AS month,
           avg(total_sales) AS avg_daily_sales,
           avg(oil_price)   AS avg_oil
    FROM daily
    GROUP BY 1
),
monthly_change AS (
    SELECT avg_daily_sales / lag(avg_daily_sales) OVER (ORDER BY month) - 1 AS sales_chg,
           avg_oil         / lag(avg_oil)         OVER (ORDER BY month) - 1 AS oil_chg
    FROM monthly
)
SELECT 'daily level'            AS measure, round(corr(oil_price, total_sales)::numeric, 3) AS correlation,
       count(oil_price)         AS n
FROM daily
UNION ALL
SELECT 'monthly level',          round(corr(avg_oil, avg_daily_sales)::numeric, 3), count(*) FROM monthly
UNION ALL
SELECT 'monthly % change',       round(corr(oil_chg, sales_chg)::numeric, 3), count(oil_chg) FROM monthly_change;
