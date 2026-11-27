-- =====================================================================
-- 10_quality_checks.sql
-- ทุก query ในไฟล์นี้ตอบคำถามเดียว: "ข้อมูลนี้เชื่อได้ไหม"
-- รัน:  docker exec -i grocery-demand-sql-db-1 psql -U grocery -d grocery < sql/10_quality_checks.sql
-- =====================================================================


-- ---------------------------------------------------------------------
-- 1. จำนวนแถวและช่วงวันที่ของแต่ละตาราง
--    เชื่อได้ไหม: ทุกตารางควรครอบคลุมช่วงเวลาเดียวกัน และจำนวนแถวต้องตรงกับไฟล์ CSV
--    (ถ้า rows > distinct_rows แปลว่ามีแถวซ้ำ เช่นเผลอรัน COPY สองรอบ)
-- ---------------------------------------------------------------------
\echo '== 1. row count & date range =='
SELECT 'sales' AS table_name, count(*) AS rows,
       (SELECT count(*) FROM (SELECT DISTINCT * FROM sales) d) AS distinct_rows,
       min(date) AS first_date, max(date) AS last_date
FROM sales
UNION ALL
SELECT 'transactions', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM transactions) d),
       min(date), max(date)
FROM transactions
UNION ALL
SELECT 'oil', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM oil) d),
       min(date), max(date)
FROM oil
UNION ALL
SELECT 'holidays_events', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM holidays_events) d),
       min(date), max(date)
FROM holidays_events
UNION ALL
SELECT 'stores', count(*),
       (SELECT count(*) FROM (SELECT DISTINCT * FROM stores) d),
       NULL, NULL                                   -- ตาราง stores ไม่มีคอลัมน์วันที่
FROM stores
ORDER BY table_name;


-- ---------------------------------------------------------------------
-- 2. วันที่ขาดหายในยอดขาย
--    สร้างปฏิทินครบทุกวันด้วย generate_series แล้ว LEFT JOIN กับ sales
--    วันที่ไหน join ไม่เจอ (s.date IS NULL) = ไม่มีข้อมูลเลยทั้งวัน
-- ---------------------------------------------------------------------
\echo '== 2a. dates with no sales rows at all =='
WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series(
        (SELECT min(date) FROM sales),
        (SELECT max(date) FROM sales),
        interval '1 day'
    ) AS d
),
sales_days AS (
    SELECT DISTINCT date FROM sales
)
SELECT c.date, to_char(c.date, 'Dy') AS weekday
FROM calendar c
LEFT JOIN sales_days s ON s.date = c.date
WHERE s.date IS NULL
ORDER BY c.date;

\echo '== 2b. Christmas (25 Dec) each year =='
WITH christmas AS (
    SELECT make_date(y, 12, 25) AS date
    FROM generate_series(
        extract(year FROM (SELECT min(date) FROM sales))::int,
        extract(year FROM (SELECT max(date) FROM sales))::int
    ) AS y
)
SELECT c.date,
       count(s.id)                 AS sales_rows,     -- 0 = ไม่มีข้อมูล
       count(s.id) > 0             AS has_data
FROM christmas c
LEFT JOIN sales s ON s.date = c.date
WHERE c.date <= (SELECT max(date) FROM sales)         -- ปีสุดท้ายข้อมูลจบก่อนธันวาคม
GROUP BY c.date
ORDER BY c.date;


-- ---------------------------------------------------------------------
-- 3. สาขาที่เปิดทีหลัง
--    รวมยอดขายทุกหมวดต่อสาขาต่อวัน -> หาวันแรกที่ยอดรวม > 0
--    ถ้าวันแรกนั้นช้ากว่าวันเริ่มของ dataset หลายเดือน แปลว่าช่วงก่อนหน้าเป็น 0 ทั้งหมด
--    (สาขายังไม่เปิด ไม่ใช่ "ขายไม่ได้") ควรตัดช่วงนี้ออกก่อนเทรนโมเดล
-- ---------------------------------------------------------------------
\echo '== 3. stores with a long all-zero period at the start =='
WITH daily_store AS (
    SELECT store_nbr, date, sum(sales) AS total_sales
    FROM sales
    GROUP BY store_nbr, date
),
first_sale AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM daily_store
    WHERE total_sales > 0
    GROUP BY store_nbr
)
SELECT f.store_nbr,
       st.city,
       (SELECT min(date) FROM sales)                         AS dataset_start,
       f.first_sale_date,
       f.first_sale_date - (SELECT min(date) FROM sales)     AS zero_days,
       round((f.first_sale_date - (SELECT min(date) FROM sales)) / 30.0, 1) AS zero_months
FROM first_sale f
JOIN stores st USING (store_nbr)
WHERE f.first_sale_date - (SELECT min(date) FROM sales) > 60   -- ศูนย์ติดกันเกิน ~2 เดือน
ORDER BY zero_days DESC;


-- ---------------------------------------------------------------------
-- 4. ราคาน้ำมันที่หายไป
--    แยกสองแบบ:
--      (a) มีแถวแต่ dcoilwtico เป็น NULL
--      (b) ไม่มีแถวเลย  -> สร้างปฏิทินแล้ว LEFT JOIN หาวันที่ไม่เจอ
--    แบบ (b) ส่วนใหญ่เป็นเสาร์-อาทิตย์ (ตลาดน้ำมันปิด) จึงแยกนับตามวันธรรมดา/สุดสัปดาห์
-- ---------------------------------------------------------------------
\echo '== 4. missing oil prices =='
WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series(
        (SELECT min(date) FROM oil),
        (SELECT max(date) FROM oil),
        interval '1 day'
    ) AS d
),
status AS (
    SELECT c.date,
           CASE
               WHEN o.date IS NULL       THEN 'no_row'
               WHEN o.dcoilwtico IS NULL THEN 'null_price'
               ELSE 'ok'
           END AS status,
           extract(isodow FROM c.date) IN (6, 7) AS is_weekend
    FROM calendar c
    LEFT JOIN oil o ON o.date = c.date
)
SELECT status,
       count(*)                                 AS days,
       count(*) FILTER (WHERE is_weekend)       AS weekend_days,
       count(*) FILTER (WHERE NOT is_weekend)   AS weekday_days
FROM status
GROUP BY status
ORDER BY status;


-- ---------------------------------------------------------------------
-- 5. ยอดขายติดลบ / onpromotion เกินจริง
--    5a: ค่าที่เป็นไปไม่ได้เลย -> sales < 0, onpromotion < 0
--    5b: onpromotion = จำนวนสินค้าในหมวดที่ลดราคา ดูค่าสูงสุดเทียบ p99 ต่อหมวด
--        ถ้า max สูงกว่า p99 หลายเท่า = ค่าโดดที่ควรตรวจ
--    5c: มีโปรโมชันแต่ขายได้ 0 (ไม่ผิดเสมอไป แต่ถ้าเยอะผิดปกติอาจเป็นข้อมูลโปรฯ ที่ไม่จริง)
-- ---------------------------------------------------------------------
\echo '== 5a. impossible values =='
SELECT count(*) FILTER (WHERE sales < 0)        AS negative_sales,
       count(*) FILTER (WHERE onpromotion < 0)  AS negative_onpromotion,
       min(sales)                               AS min_sales,
       min(onpromotion)                         AS min_onpromotion
FROM sales;

\echo '== 5b. onpromotion outliers per family (max vs p99) =='
SELECT family,
       percentile_cont(0.99) WITHIN GROUP (ORDER BY onpromotion) AS p99_onpromotion,
       max(onpromotion)                                          AS max_onpromotion,
       round((max(onpromotion)
              / NULLIF(percentile_cont(0.99) WITHIN GROUP (ORDER BY onpromotion), 0))::numeric, 1)
                                                                 AS max_over_p99
FROM sales
GROUP BY family
ORDER BY max_over_p99 DESC NULLS LAST
LIMIT 10;

\echo '== 5c. on promotion but zero sales =='
SELECT count(*)                                                    AS promo_rows,
       count(*) FILTER (WHERE sales = 0)                           AS promo_zero_sales,
       round(100.0 * count(*) FILTER (WHERE sales = 0) / count(*), 2) AS pct
FROM sales
WHERE onpromotion > 0;


-- ---------------------------------------------------------------------
-- 6. หมวดสินค้าที่ "ไม่ได้บันทึกยอด" ทั้งประเทศเป็นช่วงยาว
--    รวมยอดทุกสาขาต่อหมวดต่อวัน ถ้าได้ 0 พร้อมกันทั้ง 54 สาขา หลังจากหมวดนั้นเคยมียอดแล้ว
--    แทบเป็นไปไม่ได้ที่ไม่มีใครซื้อเลย -> น่าจะเป็นข้อมูลไม่ได้บันทึก (missing) ไม่ใช่ยอด 0 จริง
--    ตัดวันที่ 1 ม.ค. ออก (ร้านส่วนใหญ่ปิดจริง)
--    ผลกระทบ: YoY ปี 2014-2015 ใน 20_yoy_monthly_growth.sql แกว่งผิดปกติเพราะเรื่องนี้
-- ---------------------------------------------------------------------
\echo '== 6. families with nationwide zero-sales days (likely unrecorded) =='
WITH family_day AS (
    SELECT family, date, sum(sales) AS total_sales
    FROM sales
    GROUP BY family, date
),
first_sale AS (
    SELECT family, min(date) AS first_sale_date
    FROM family_day WHERE total_sales > 0
    GROUP BY family
)
SELECT fd.family,
       count(*)     AS zero_days,
       min(fd.date) AS first_zero_day,
       max(fd.date) AS last_zero_day
FROM family_day fd
JOIN first_sale f USING (family)
WHERE fd.total_sales = 0
  AND fd.date > f.first_sale_date
  AND NOT (extract(month FROM fd.date) = 1 AND extract(day FROM fd.date) = 1)
GROUP BY fd.family
HAVING count(*) > 7
ORDER BY zero_days DESC;
