-- =====================================================================
-- 30 | Index สำหรับ query แบบ "สาขา X หมวด Y ช่วงวันที่ Z"
-- ผลวัดก่อน/หลัง ดู docs/performance.md
-- =====================================================================
-- ลำดับคอลัมน์: คอลัมน์ที่กรองด้วย "=" ไว้หน้า (store_nbr, family)  คอลัมน์ที่กรองด้วย "ช่วง" ไว้ท้าย (date)
-- index (date, store_nbr, family) ที่มากับ UNIQUE constraint อยู่แล้ว ใช้ได้ไม่ดีกับ query นี้
-- เพราะต้องไล่อ่านทุกแถวของปี 2016 ใน index ก่อนแล้วค่อยกรองสาขา/หมวด
CREATE INDEX IF NOT EXISTS idx_sales_store_family_date
    ON sales (store_nbr, family, date);

ANALYZE sales;
