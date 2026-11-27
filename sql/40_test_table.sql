-- =====================================================================
-- 40 | ตาราง test (16 วันถัดจากวันสุดท้ายของ train: 2017-08-16 .. 2017-08-31)
-- ไม่มีคอลัมน์ sales เพราะเป็นสิ่งที่ต้องทำนาย ใช้ตอนสร้าง feature ของแถว test และส่ง Kaggle
-- =====================================================================
CREATE TABLE IF NOT EXISTS test (
    id          BIGINT PRIMARY KEY,
    date        DATE NOT NULL,
    store_nbr   INTEGER NOT NULL REFERENCES stores(store_nbr),
    family      TEXT NOT NULL,
    onpromotion INTEGER NOT NULL,
    UNIQUE (date, store_nbr, family)
);

TRUNCATE test;
COPY test FROM '/data/raw/test.csv' WITH (FORMAT csv, HEADER true);
ANALYZE test;
