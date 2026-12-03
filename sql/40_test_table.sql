-- =====================================================================
-- 40 | test table (16 days after the last training day: 2017-08-16 .. 2017-08-31)
-- No sales column, since that is what we predict. Used to build features for test rows and for the Kaggle submission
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
