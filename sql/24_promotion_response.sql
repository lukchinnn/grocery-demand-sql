-- =====================================================================
-- 24 | หมวดไหนตอบสนองต่อโปรโมชันมากที่สุด
-- เทคนิค: CASE WHEN onpromotion > 0 + AVG
-- =====================================================================
-- 1) แบ่งแถวเป็น "มีโปร" / "ไม่มีโปร" ด้วย CASE WHEN onpromotion > 0
-- 2) AVG(sales) ของแต่ละกลุ่มต่อหมวด แล้วคำนวณ lift = มีโปร / ไม่มีโปร
-- ตัดข้อมูลที่จะทำให้ผลเพี้ยนออก:
--   * ก่อน 2014-04-01 onpromotion เป็น 0 ทั้งหมด (ยังไม่เริ่มเก็บข้อมูลโปร) -> ไม่ใช่ "ไม่มีโปร" จริง
--   * ช่วงก่อนสาขาเปิด (ยอด 0) -> ทำให้ค่าเฉลี่ยกลุ่มไม่มีโปรต่ำเกินจริง
--   * หมวดที่มีแถวโปรน้อยกว่า 1,000 แถว ค่าเฉลี่ยไม่น่าเชื่อถือ
-- ข้อควรระวัง: นี่เป็น correlation ไม่ใช่ causal ร้านอาจจัดโปรในช่วงที่ขายดีอยู่แล้ว

WITH promo_start AS (
    SELECT min(date) AS d FROM sales WHERE onpromotion > 0
),
opened AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM sales WHERE sales > 0
    GROUP BY store_nbr
),
s AS (
    SELECT sa.family,
           sa.sales,
           CASE WHEN sa.onpromotion > 0 THEN 'promo' ELSE 'no_promo' END AS promo_flag
    FROM sales sa
    JOIN opened o USING (store_nbr)
    WHERE sa.date >= (SELECT d FROM promo_start)
      AND sa.date >= o.first_sale_date
)
SELECT family,
       count(*) FILTER (WHERE promo_flag = 'promo')                      AS promo_rows,
       round(avg(sales) FILTER (WHERE promo_flag = 'no_promo')::numeric, 1) AS avg_sales_no_promo,
       round(avg(sales) FILTER (WHERE promo_flag = 'promo')::numeric, 1)    AS avg_sales_promo,
       round((avg(sales) FILTER (WHERE promo_flag = 'promo')
            / NULLIF(avg(sales) FILTER (WHERE promo_flag = 'no_promo'), 0))::numeric, 2) AS lift
FROM s
GROUP BY family
HAVING count(*) FILTER (WHERE promo_flag = 'promo') >= 1000
ORDER BY lift DESC NULLS LAST;
