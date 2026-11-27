-- =====================================================================
-- 23 | วันหยุดระดับประเทศทำให้ยอดขายเปลี่ยนไปเท่าไร
-- เทคนิค: JOIN holidays โดยจัดการ transferred ให้ถูก
-- =====================================================================
-- กติกาจากหน้าข้อมูล Kaggle:
--   * type='Holiday' ที่ transferred = TRUE  -> รัฐย้ายวันหยุดไปวันอื่นแล้ว วันนี้เป็น "วันปกติ" ห้ามนับ
--   * type='Transfer'                        -> วันที่ถูกย้ายมาหยุดจริง ต้องนับ
--   * type='Bridge' / 'Additional'           -> วันหยุดเพิ่ม นับ
--   * type='Work Day'                        -> วันเสาร์ที่ต้องมาทำงานชดเชย ไม่ใช่วันหยุด
--   * type='Event'                           -> เหตุการณ์ (เช่น แผ่นดินไหว ฟุตบอลโลก) ไม่ใช่วันหยุด
--   * ใช้เฉพาะ locale = 'National' (วันหยุดเมือง/จังหวัดไม่กระทบทุกสาขา)
--
-- วิธีวัดผล: เทียบยอดรวมของวันหยุด กับค่าเฉลี่ย "วันเดียวกันในสัปดาห์" ที่ไม่ใช่วันหยุด
-- ในช่วง ±28 วัน (ตัดผลของวันในสัปดาห์และฤดูกาลออก) -> lift_pct
-- ใช้ EXISTS / DISTINCT แทน JOIN ตรง ๆ เพื่อไม่ให้แถวยอดขายถูกนับซ้ำในวันที่มีหลายเหตุการณ์

WITH national_holiday AS (
    SELECT DISTINCT date,
           first_value(description) OVER (PARTITION BY date ORDER BY type, description) AS description
    FROM holidays_events
    WHERE locale = 'National'
      AND type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
),
daily AS (
    SELECT date, sum(sales) AS total_sales
    FROM sales
    GROUP BY date
),
daily_flag AS (
    SELECT d.*,
           EXISTS (SELECT 1 FROM national_holiday h WHERE h.date = d.date) AS is_holiday
    FROM daily d
),
holiday_vs_baseline AS (
    SELECT h.date,
           h.description,
           hd.total_sales,
           (SELECT avg(n.total_sales)
            FROM daily_flag n
            WHERE NOT n.is_holiday
              AND extract(dow FROM n.date) = extract(dow FROM h.date)
              AND n.date BETWEEN h.date - 28 AND h.date + 28) AS baseline
    FROM national_holiday h
    JOIN daily hd ON hd.date = h.date          -- วันที่ร้านปิด (25 ธ.ค.) ไม่มีข้อมูลก็จะหลุดไปเอง
)
-- ผลรายเทศกาล (เฉลี่ยทุกปี)
SELECT regexp_replace(description, '^(Traslado|Puente) ', '') AS holiday,
       count(*)                                                AS days,
       round(avg(100.0 * (total_sales / baseline - 1))::numeric, 1) AS avg_lift_pct
FROM holiday_vs_baseline
GROUP BY 1
ORDER BY avg_lift_pct DESC;

-- ภาพรวมทุกวันหยุดระดับประเทศ เทียบวันปกติ
WITH national_holiday AS (
    SELECT DISTINCT date
    FROM holidays_events
    WHERE locale = 'National'
      AND type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
),
daily AS (
    SELECT date, sum(sales) AS total_sales FROM sales GROUP BY date
)
SELECT CASE WHEN h.date IS NULL THEN 'normal day' ELSE 'national holiday' END AS day_kind,
       count(*)                          AS days,
       round(avg(d.total_sales)::numeric, 0) AS avg_daily_sales
FROM daily d
LEFT JOIN national_holiday h ON h.date = d.date
GROUP BY 1;
