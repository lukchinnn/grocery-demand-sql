-- =====================================================================
-- 30 | Index for queries of the form "store X, family Y, date range Z"
-- Before/after measurements: docs/performance.md
-- =====================================================================
-- Column order: equality-filtered columns first (store_nbr, family), the range-filtered column last (date)
-- The (date, store_nbr, family) index that comes with the UNIQUE constraint works poorly for this query
-- because it has to scan every 2016 entry in the index before filtering by store and family
CREATE INDEX IF NOT EXISTS idx_sales_store_family_date
    ON sales (store_nbr, family, date);

ANALYZE sales;
