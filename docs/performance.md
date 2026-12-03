# Performance: indexes and a materialized view

## Summary

| Change | Before | After | Speed-up |
|---|---|---|---|
| Composite index `(store_nbr, family, date)` on the 3M-row `sales` table | 34.8 ms (Parallel Seq Scan) | **0.145 ms** (Bitmap Index Scan) | **~240×** |
| Materialized view of daily sales per store: query 22 (weekday × store type) | 222 ms | **29 ms** | **~7.5×** |
| Materialized view: quality check 3 (store opening dates) | 138 ms | **6.8 ms** | **~20×** |

**Environment:** PostgreSQL 16.16 in Docker on a local machine (16 cores, 14 GB RAM, `shared_buffers = 128MB`).
Every figure is the **median of 9 runs** (7 for the materialized view) after 1 warm-up run (warm cache), taken from
the Execution Time of `EXPLAIN ANALYZE`. `VACUUM ANALYZE sales` was run before each scenario, and each index
scenario ran inside `BEGIN ... ROLLBACK`, so the real database was not changed.

---

## Benchmark query

"Daily sales of store 44, family GROCERY I, in 2016" returns 365 of 3,000,888 rows (0.01%).

```sql
EXPLAIN ANALYZE
SELECT date, sales FROM sales
WHERE store_nbr = 44 AND family = 'GROCERY I'
  AND date BETWEEN '2016-01-01' AND '2016-12-31';
```

> Note: `sales` already has `UNIQUE (date, store_nbr, family)` from the schema, and PostgreSQL automatically
> creates an index in the order `(date, store_nbr, family)` for it. To measure "no index", the constraint was
> dropped temporarily inside a transaction and then rolled back; otherwise there would be no Seq Scan.

---

## 1. No index → Seq Scan

```
Gather  (actual time=32.732..53.358 rows=365 loops=1)
  Workers Launched: 2
  Buffers: shared hit=224 read=27581
  ->  Parallel Seq Scan on sales  (actual time=31.404..50.605 rows=122 loops=3)
        Filter: ((date >= '2016-01-01') AND (date <= '2016-12-31') AND (store_nbr = 44) AND (family = 'GROCERY I'))
        Rows Removed by Filter: 1000174
Execution Time: 53.394 ms
```

**Median 34.8 ms** (53 ms on the first run, which read from disk)

- With no usable index, PostgreSQL has to read **every row** (27,805 pages ≈ 217 MB) and filter it.
- `Rows Removed by Filter: 1000174` × 3 workers = almost 3 million rows discarded to keep 365.
- Two parallel workers do not help much, because the main cost is reading the whole table.

## 2–3. Index on `(store_nbr, family, date)` → index used

```sql
CREATE INDEX idx_sales_store_family_date ON sales (store_nbr, family, date);
```

```
Bitmap Heap Scan on sales  (actual time=0.056..0.240 rows=365 loops=1)
  Recheck Cond: ((store_nbr = 44) AND (family = 'GROCERY I') AND (date >= '2016-01-01') AND (date <= '2016-12-31'))
  Heap Blocks: exact=365
  Buffers: shared hit=369
  ->  Bitmap Index Scan on idx_sales_store_family_date  (actual time=0.033..0.033 rows=365 loops=1)
        Index Cond: ((store_nbr = 44) AND (family = 'GROCERY I') AND (date >= '2016-01-01') AND (date <= '2016-12-31'))
        Buffers: shared hit=4
Execution Time: 0.258 ms
```

**Median 0.145 ms**, **~240× faster**, reading 369 pages instead of 27,805 (~75× fewer).

**Why a Bitmap Index Scan rather than an Index Scan:** both use the index; they differ in how they read the table.
The data was loaded in date order, so store 44's 365 days sit in 365 different pages (`Heap Blocks: exact=365`).
A bitmap scan first collects all page locations from the index, then reads them in physical order, which is cheaper
than jumping around row by row when hundreds of pages are involved. The planner chose this on its own.

Index size: 114 MB (table: 217 MB). That is the cost, and `INSERT`s become slightly slower because the index has
to be updated too.

## 4. Column order reversed: `(date, store_nbr, family)`

```
Index Scan using idx_sales_date_store_family on sales  (actual time=0.012..9.278 rows=365 loops=1)
  Index Cond: ((date >= '2016-01-01') AND (date <= '2016-12-31') AND (store_nbr = 44) AND (family = 'GROCERY I'))
  Buffers: shared hit=3500
Execution Time: 9.297 ms
```

**Median 7.9 ms**: still faster than no index (~4.4×), but **~55× slower** than `(store_nbr, family, date)`,
reading 3,500 index pages instead of 4.

### Why column order matters

A B-tree index sorts by the first column, then by the second column within equal first values, and so on, like a
phone book sorted by last name, then first name.

With **`(store_nbr, family, date)`**, the wanted rows are **contiguous** in the index:

```
... | 44, GROCERY I, 2015-12-31 | 44, GROCERY I, 2016-01-01 ... 44, GROCERY I, 2016-12-31 | 44, GROCERY I, 2017-01-01 | ...
                                 ^ jump here                         read sequentially to here ^
```

PostgreSQL jumps straight to `(44, 'GROCERY I', '2016-01-01')` and reads 365 consecutive entries. Done, using
only 4 index pages.

With **`(date, store_nbr, family)`**, the wanted rows are **scattered** across the whole year:

```
2016-01-01, 1, AUTOMOTIVE | ... | 2016-01-01, 44, GROCERY I ✓ | ... 1,782 entries per day ... | 2016-01-02, 1, AUTOMOTIVE | ...
```

`date BETWEEN` is a range, so PostgreSQL can only use it to set the start (2016-01-01) and end (2016-12-31).
It then has to **scan every 2016 entry** (54 stores × 33 families × 366 days ≈ 650,000 entries) and check
`store_nbr` / `family` on each, keeping 365 (1 in 1,782).

**Rule:** put columns filtered with `=` **first** and the column filtered with a **range** (`BETWEEN`, `<`, `>`)
**last**. Once a range column is reached, the following index columns can no longer narrow the scan.

### All scenarios

| Index | Plan | Buffers | Median |
|---|---|---|---|
| None | Parallel Seq Scan | 27,805 | 34.8 ms |
| `(date, store_nbr, family)` | Index Scan | 3,500 | 7.9 ms |
| `(store_nbr, family, date)` | Bitmap Index Scan | 369 | **0.145 ms** |
| Both (the real state after creation) | the planner picks `(store_nbr, family, date)` | 369 | 0.155 ms |

Current database state: both indexes are kept. `(date, store_nbr, family)` has to stay because it backs the UNIQUE
constraint that prevents duplicate rows; `idx_sales_store_family_date` is created by `sql/30_indexes.sql`.

---

## Materialized view of daily sales per store

File: `sql/31_mv_store_daily_sales.sql`

Several analysis queries (22, 25, quality check 3) start by collapsing 33 families into one row per store per day,
which reads and `GROUP BY`s 3 million rows on every run. `mv_store_daily_sales` computes that result once and
stores it as a real table.

| | `sales` | `mv_store_daily_sales` |
|---|---|---|
| Rows | 3,000,888 | 90,936 (33× fewer) |
| Size | 423 MB (with indexes) | 8 MB |

Columns: `store_nbr, date, total_sales, items_on_promotion, families_with_sales, is_open`
(`is_open = FALSE` marks the 6,729 rows before a store opened; filter with `WHERE is_open` instead of writing a CTE
to find opening dates every time).

| Query | From `sales` | From the MV | Speed-up | Result |
|---|---|---|---|---|
| 22 weekday × store type | 222 ms | 29 ms | ~7.5× | identical rows |
| 10 check 3, late-opening stores | 138 ms | 6.8 ms | ~20× | identical rows |

### Trade-offs

- **Not refreshed automatically.** A materialized view is a snapshot taken when it was built; refresh it after
  loading new data:
  ```sql
  REFRESH MATERIALIZED VIEW CONCURRENTLY mv_store_daily_sales;
  ```
  `CONCURRENTLY` keeps the view readable during the refresh, but requires a UNIQUE index (`store_nbr, date`),
  which is already created. A full refresh takes about 1 second on this data.
- **Suited to analysis and reporting** where data changes in batches (daily), not to data that must be visible as
  soon as it is inserted.
- **Only at the stored grain.** Per-family questions still need `sales` or another materialized view.
- Compared with an index: an index **finds rows quickly** but still aggregates on every run, while a materialized
  view **pre-computes the aggregate**, which helps queries that scan and `GROUP BY` many rows, where an index helps
  little.

---

## Reproducing

```bash
docker compose exec -T db psql -U grocery -d grocery -f /sql/30_indexes.sql
docker compose exec -T db psql -U grocery -d grocery -f /sql/31_mv_store_daily_sales.sql
```

Measuring without the index, without changing the real data:

```sql
BEGIN;
ALTER TABLE sales DROP CONSTRAINT sales_date_store_nbr_family_key;
DROP INDEX IF EXISTS idx_sales_store_family_date;
EXPLAIN (ANALYZE, BUFFERS)
SELECT date, sales FROM sales
WHERE store_nbr = 44 AND family = 'GROCERY I'
  AND date BETWEEN '2016-01-01' AND '2016-12-31';
ROLLBACK;
```

Timings differ between machines; what should stay the same is the **plan type** and the **buffer counts**.
