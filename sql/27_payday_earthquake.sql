-- =====================================================================
-- 27 | วันเงินเดือนออก และแผ่นดินไหวปี 2016 มีผลต่อยอดขายแค่ไหน
-- เทคนิค: ระบุช่วงวันที่ + เทียบกับช่วงปกติ
-- =====================================================================
-- จากหน้าข้อมูล Kaggle:
--   * เงินเดือนภาครัฐออกทุก 2 สัปดาห์: วันที่ 15 และวันสุดท้ายของเดือน
--   * แผ่นดินไหว 7.8 เกิด 16 เม.ย. 2016 คนแห่บริจาคน้ำและของจำเป็น กระทบยอดขายหลายสัปดาห์


-- ---------------------------------------------------------------------
-- 27a. วันเงินเดือนออก
--   ระบุวัน: วันที่ 15 หรือ date = วันสุดท้ายของเดือน (date_trunc เดือนถัดไป - 1 วัน)
--   รวม "วันถัดไป" ด้วย เพราะคนมักไปซื้อหลังเงินเข้า
--   เทียบกับวันอื่นที่เป็นวันเดียวกันในสัปดาห์ (ตัดผลเสาร์-อาทิตย์ออก) แล้วเฉลี่ยรวม
--   ตัดวันที่ 1 ม.ค. ออก (ร้านส่วนใหญ่ปิด ยอดเกือบ 0) เพราะชนกับ "วันหลังเงินออก" ของ 31 ธ.ค.
-- ---------------------------------------------------------------------
\echo '== 27a. payday effect =='
WITH daily AS (
    SELECT date, sum(sales) AS total_sales
    FROM sales
    WHERE NOT (extract(month FROM date) = 1 AND extract(day FROM date) = 1)
    GROUP BY date
),
tagged AS (
    SELECT date,
           total_sales,
           extract(dow FROM date) AS dow,
           CASE
               WHEN extract(day FROM date) = 15
                 OR date = (date_trunc('month', date) + interval '1 month - 1 day')::date
                    THEN 'payday'
               WHEN extract(day FROM date) = 16
                 OR extract(day FROM date) = 1
                    THEN 'day after payday'
               ELSE 'other'
           END AS day_kind
    FROM daily
),
dow_baseline AS (
    -- ค่าเฉลี่ยวันปกติแยกตามวันในสัปดาห์ และแยกปี (ตัด trend การเติบโต)
    SELECT extract(year FROM date) AS yr, dow, avg(total_sales) AS baseline
    FROM tagged
    WHERE day_kind = 'other'
    GROUP BY 1, 2
)
SELECT t.day_kind,
       count(*)                                                   AS days,
       round(avg(100.0 * (t.total_sales / b.baseline - 1))::numeric, 1) AS avg_lift_vs_same_weekday_pct
FROM tagged t
JOIN dow_baseline b ON b.yr = extract(year FROM t.date) AND b.dow = t.dow
GROUP BY t.day_kind
ORDER BY t.day_kind;


-- ---------------------------------------------------------------------
-- 27b. แผ่นดินไหว 16 เม.ย. 2016
--   ช่วงก่อน : 4 สัปดาห์ก่อนเกิด  2016-03-19 .. 2016-04-15
--   ช่วงหลัง : 4 สัปดาห์หลังเกิด  2016-04-16 .. 2016-05-13
--   ใช้ 28 วันเท่ากันพอดี -> มีวันในสัปดาห์ครบชุดละ 4 วัน ไม่เอียง
--   แยกสาขาในจังหวัด Manabi (ศูนย์กลางแผ่นดินไหว) กับที่อื่น
--   และเทียบกับช่วงเดียวกันของปี 2015 เพื่อดูว่าเป็นฤดูกาลปกติหรือไม่
-- ---------------------------------------------------------------------
\echo '== 27b. earthquake 2016-04-16: 4 weeks before vs after =='
WITH s AS (
    SELECT CASE WHEN st.state = 'Manabi' THEN 'Manabi (epicentre)' ELSE 'other provinces' END AS region,
           sa.date,
           sa.sales
    FROM sales sa
    JOIN stores st USING (store_nbr)
),
windows AS (
    SELECT region,
           sum(sales) FILTER (WHERE date BETWEEN '2016-03-19' AND '2016-04-15') / 28 AS before_2016,
           sum(sales) FILTER (WHERE date BETWEEN '2016-04-16' AND '2016-05-13') / 28 AS after_2016,
           sum(sales) FILTER (WHERE date BETWEEN '2015-03-21' AND '2015-04-17') / 28 AS before_2015,
           sum(sales) FILTER (WHERE date BETWEEN '2015-04-18' AND '2015-05-15') / 28 AS after_2015
    FROM s
    GROUP BY region
)
SELECT region,
       round(before_2016::numeric, 0)                             AS avg_daily_before,
       round(after_2016::numeric, 0)                              AS avg_daily_after,
       round((100 * (after_2016 / before_2016 - 1))::numeric, 1)  AS change_2016_pct,
       round((100 * (after_2015 / before_2015 - 1))::numeric, 1)  AS same_window_2015_pct,  -- ฤดูกาลปกติ
       round((100 * ((after_2016 / before_2016) - (after_2015 / before_2015)))::numeric, 1)
                                                                  AS earthquake_effect_pp
FROM windows
ORDER BY region;

\echo '== 27c. earthquake: which families moved most (all stores) =='
WITH f AS (
    SELECT family,
           sum(sales) FILTER (WHERE date BETWEEN '2016-03-19' AND '2016-04-15') AS before,
           sum(sales) FILTER (WHERE date BETWEEN '2016-04-16' AND '2016-05-13') AS after
    FROM sales
    GROUP BY family
)
SELECT family,
       round(before::numeric, 0)                          AS sales_4w_before,
       round(after::numeric, 0)                           AS sales_4w_after,
       round((100 * (after / NULLIF(before, 0) - 1))::numeric, 1) AS change_pct
FROM f
ORDER BY change_pct DESC NULLS LAST
LIMIT 10;
