-- =====================================================================
-- 40_monitoring.sql | Monitoring ผลพยากรณ์ด้วย SQL
-- คำถาม: error สูงที่ (1) หมวดไหน (2) สาขาประเภทไหน (3) ในวันหยุดหรือไม่
-- ใช้ผล holdout (split = 'holdout', 2017-07-31 .. 2017-08-15) เพราะมียอดขายจริงให้เทียบ
-- ที่มา: forecast_results เขียนจาก notebooks/forecast.ipynb
-- รัน:  docker exec -i grocery-demand-sql-db-1 psql -U grocery -d grocery < sql/40_monitoring.sql
-- =====================================================================
--
-- Metric ที่ใช้ทุก query
--   rmsle    = sqrt(avg( (ln(1+pred) - ln(1+actual))^2 ))   error แบบ "สัดส่วน" (metric ของ Kaggle)
--   mae      = avg(|pred - actual|)                            error เป็น "จำนวนชิ้น"
--   bias_pct = sum(pred - actual) / sum(actual)                บวก = ทายเกิน, ลบ = ทายขาด
--   rmsle_baseline = RMSLE ของ baseline mean_16_43 ในกลุ่มเดียวกัน
--     ถ้าโมเดลแพ้ baseline ในกลุ่มไหน แปลว่ากลุ่มนั้นโมเดลเรียนผิดทาง ไม่ใช่แค่ "ทายยาก"
-- =====================================================================


-- ---------------------------------------------------------------------
-- VIEW ฐาน: 1 แถว = 1 สาขา x 1 หมวด x 1 วัน พร้อม error และประเภทวันหยุด
-- JOIN stores เพื่อเอา type / city / state ของสาขา
-- วันหยุดใช้กติกาเดียวกับ 41_features_view.sql:
--   * transferred = TRUE  -> วันนั้นถูกย้ายไปหยุดวันอื่น = วันปกติ
--     (ใน holdout: 2017-08-10 Primer Grito de Independencia ถูกย้ายไปหยุด 2017-08-11)
--   * Local / Regional นับเฉพาะสาขาที่อยู่ในเมือง/จังหวัดนั้น
--   * ใช้ EXISTS ไม่ JOIN ตรง ๆ เพื่อไม่ให้แถวซ้ำในวันที่มีหลายเหตุการณ์
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW forecast_errors AS
WITH holiday AS (
    SELECT DISTINCT date, locale, locale_name
    FROM holidays_events
    WHERE type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
)
SELECT f.date,
       f.store_nbr,
       f.family,
       st.type  AS store_type,
       st.cluster,
       st.city,
       st.state,
       f.actual,
       f.pred_model,
       f.pred_mean,
       ln(1 + f.pred_model) - ln(1 + f.actual) AS log_err,
       ln(1 + f.pred_mean)  - ln(1 + f.actual) AS log_err_baseline,
       f.pred_model - f.actual                 AS err,
       CASE
           WHEN EXISTS (SELECT 1 FROM holiday h
                        WHERE h.date = f.date AND h.locale = 'National')                  THEN 'national holiday'
           WHEN EXISTS (SELECT 1 FROM holiday h
                        WHERE h.date = f.date
                          AND ((h.locale = 'Regional' AND h.locale_name = st.state)
                            OR (h.locale = 'Local'    AND h.locale_name = st.city)))      THEN 'local holiday'
           ELSE 'normal day'
       END AS day_kind
FROM forecast_results f
JOIN stores st ON st.store_nbr = f.store_nbr
WHERE f.split = 'holdout';


-- ---------------------------------------------------------------------
-- 0. ภาพรวม (ไว้เป็นเส้นอ้างอิงของทุกตารางด้านล่าง)
-- ---------------------------------------------------------------------
\echo '== 0. overall =='
SELECT count(*)                                              AS rows,
       round(sqrt(avg(log_err ^ 2))::numeric, 4)             AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 4)    AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                      AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)     AS bias_pct
FROM forecast_errors;


-- ---------------------------------------------------------------------
-- 1. Error ตามหมวดสินค้า
--    เรียงด้วย RMSLE (สัดส่วน) แต่แสดง MAE และส่วนแบ่ง error คู่กัน เพราะสองตัวนี้ชี้คนละเรื่อง:
--      RMSLE สูง = ทายผิดมากเมื่อเทียบกับขนาดยอด (มักเป็นหมวดยอดน้อย ผันผวน)
--      share_of_abs_error สูง = หมวดที่ทำให้ "ของขาด/ของล้น" เป็นจำนวนชิ้นมากที่สุดในทางธุรกิจ
-- ---------------------------------------------------------------------
\echo '== 1. error by family (top 10 by RMSLE) =='
SELECT family,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / NULLIF(sum(actual), 0))::numeric, 1)    AS bias_pct,
       round((100 * sum(abs(err)) / sum(sum(abs(err))) OVER ())::numeric, 1) AS share_of_abs_error_pct
FROM forecast_errors
GROUP BY family
ORDER BY rmsle DESC
LIMIT 10;

\echo '== 1b. error by family (top 5 by share of absolute error) =='
SELECT family,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / NULLIF(sum(actual), 0))::numeric, 1)    AS bias_pct,
       round((100 * sum(abs(err)) / sum(sum(abs(err))) OVER ())::numeric, 1) AS share_of_abs_error_pct
FROM forecast_errors
GROUP BY family
ORDER BY share_of_abs_error_pct DESC
LIMIT 5;


-- ---------------------------------------------------------------------
-- 2. Error ตามประเภทสาขา (stores.type A-E)
--    avg_daily_sales_per_series บอกขนาดสาขา เพื่อดูว่า error สัมพันธ์กับขนาดไหม
-- ---------------------------------------------------------------------
\echo '== 2. error by store type =='
SELECT store_type,
       count(DISTINCT store_nbr)                                       AS stores,
       round(avg(actual)::numeric, 1)                                  AS avg_daily_sales_per_series,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY store_type
ORDER BY rmsle DESC;

\echo '== 2b. worst 5 stores =='
SELECT store_nbr, store_type, city,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY store_nbr, store_type, city
ORDER BY rmsle DESC
LIMIT 5;


-- ---------------------------------------------------------------------
-- 3. Error ในวันหยุดเทียบวันปกติ
--    ⚠ holdout มีแค่ 16 วัน: วันหยุดระดับประเทศ 1 วัน (08-11) และวันหยุดท้องถิ่น
--    แค่ 2 วันในบางสาขา -> ตัวอย่างน้อย อ่านเป็น "สัญญาณ" ไม่ใช่ข้อสรุป
-- ---------------------------------------------------------------------
\echo '== 3. error by day kind =='
SELECT day_kind,
       count(DISTINCT date)                                            AS days,
       count(DISTINCT store_nbr)                                       AS stores,
       count(*)                                                        AS rows,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY day_kind
ORDER BY rmsle DESC;

-- 3b. error รายวัน: ดูว่าวันหยุดโดดออกมาจากวันอื่นจริงไหม
--     และเช็กกติกา transferred: 08-10 (ถูกย้าย = วันปกติ) vs 08-11 (วันหยุดจริง)
\echo '== 3b. error by date =='
SELECT date,
       to_char(date, 'Dy')                                             AS dow,
       max(day_kind) FILTER (WHERE day_kind <> 'normal day')           AS holiday_in_some_store,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY date
ORDER BY date;


-- ---------------------------------------------------------------------
-- 4. รวมสามมิติ: กลุ่ม (ประเภทสาขา x หมวด) ที่แย่ที่สุด
--    ตัดกลุ่มที่ยอดขายรวมน้อยมากออก (< 100 ชิ้นใน 16 วัน) เพราะ RMSLE ของกลุ่มเล็กแกว่งง่าย
-- ---------------------------------------------------------------------
\echo '== 4. worst store type x family (min 100 units sold) =='
SELECT store_type,
       family,
       round(sum(actual)::numeric, 0)                                  AS units_sold,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY store_type, family
HAVING sum(actual) >= 100
ORDER BY rmsle DESC
LIMIT 10;
