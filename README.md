# Grocery Demand Forecasting on PostgreSQL

[![pipeline](https://github.com/lukchinnn/grocery-demand-sql/actions/workflows/pipeline.yml/badge.svg)](https://github.com/lukchinnn/grocery-demand-sql/actions/workflows/pipeline.yml)

Forecasting 16 days of daily sales for 1,782 store × product-family series
(54 stores, Corporación Favorita, Ecuador) with a SQL-first pipeline.

Data: [Kaggle – Store Sales: Time Series Forecasting](https://www.kaggle.com/competitions/store-sales-time-series-forecasting)
(3,000,888 daily sales rows, 2013-01-01 to 2017-08-15).

## Quick demo (no Kaggle account)

```bash
make demo        # synthetic data -> PostgreSQL -> all SQL -> model -> monitoring
make demo-down   # remove the demo database
```

Needs Docker with Compose v2, `make`, and Python 3.10–3.13 with `venv`. The demo builds its own data
(3 stores × 5 families × 2 years) and uses a separate database on port 5433, so it never touches the real one.

> **Every result in this README comes from the real Kaggle data, not from the demo.** Demo numbers come from
> invented data and say nothing about forecast quality.

The generator ([`scripts/make_sample_data.py`](scripts/make_sample_data.py)) plants the same kinds of problems as
the real data: missing 25 December, a late-opening store, missing oil prices, an unrecorded family and missing
promotions. GitHub Actions runs `make demo` on every push ([`.github/workflows/pipeline.yml`](.github/workflows/pipeline.yml)):
it fails if any SQL statement or notebook cell errors. The badge shows that the pipeline runs end to end on demo
data, not that the forecasts are accurate.

Analyses that need 2014–early 2015 data (store growth, the 2015 earthquake comparison) return empty
or `NULL` results in the demo.

## Key results

Scored on a time-based holdout of the last 16 days of training data (2017-07-31 to 2017-08-15, 28,512 rows):

| Method                      | RMSLE     | MAE      |
|-----------------------------|-----------|----------|
| Seasonal naive (lag 21)     | 0.633     | 92.7     |
| Rolling mean (days 16–43)   | 0.550     | 99.0     |
| **HistGradientBoosting**    | **0.399** | **69.8** |

**Kaggle leaderboard: RMSLE 0.41865** on the real test period (2017-08-16 to 2017-08-31), which is hidden
from the model. The model is retrained on all training data before predicting it.

- **The model cuts RMSLE by 27% against the strongest baseline** (0.550 → 0.399), and by 37% against seasonal naive.
  MAE drops from 99.0 to 69.8 units per series-day. Overall bias is +2.4%, but this hides
  large offsetting errors: daily bias runs from −10.2% (1 Aug) to +20.9% (13 Aug).
- **Half of the absolute error comes from two families.** BEVERAGES (25.7%) and GROCERY I (23.6%) are the largest
  sources of error in units, even though their relative error (RMSLE 0.26 / 0.21) is among the lowest.
  Reducing errors for these two families has the largest effect on stock levels.
- **Seasonal spikes the lags cannot see are the main weakness.** SCHOOL AND OFFICE SUPPLIES has the worst RMSLE (0.685)
  and is under-forecast by 69%. Back-to-school demand jumps in August (store 44: from at most 19 units a day in June–July to 87–740 during the holdout), and
  no feature encodes the school calendar. The model still beats the baseline here (1.879).

![Actual vs forecast](docs/img/03_actual_vs_forecast.png)

## Architecture

```
CSV → PostgreSQL (Docker) → SQL quality checks → SQL feature view
    → Python model → forecast_results table → SQL monitoring
```

| Stage | File |
|---|---|
| Schema + load | `sql/01_schema.sql`, `sql/02_load.sql` |
| Data quality checks | `sql/10_quality_checks.sql` |
| Exploratory analysis | `sql/20_*.sql` … `sql/27_*.sql` |
| Indexes + materialized view | `sql/30_indexes.sql`, `sql/31_mv_store_daily_sales.sql` |
| Test table + feature view | `sql/40_test_table.sql`, `sql/41_features_view.sql` |
| Model, metrics, write-back, Kaggle submission | `notebooks/forecast.ipynb` |
| Error monitoring | `sql/50_monitoring.sql` |
| README figures | `scripts/make_figures.py` |
| Synthetic demo data | `scripts/make_sample_data.py` |
| Run everything | `Makefile` |

All features (lags, rolling means, holiday flags, the oil price from 16 days earlier) are computed in SQL.
Python only reads `features`, fits the model, and writes predictions back.

## Schema

```mermaid
erDiagram
    stores ||--o{ sales : "store_nbr"
    stores ||--o{ transactions : "store_nbr"
    stores ||--o{ test : "store_nbr"
    stores {
        int store_nbr PK
        text city
        text state
        text type
        int cluster
    }
    sales {
        bigint id PK
        date date "UNIQUE (date, store_nbr, family)"
        int store_nbr FK
        text family
        float sales
        int onpromotion
    }
    transactions {
        date date PK
        int store_nbr PK, FK
        int transactions
    }
    oil {
        date date PK
        float dcoilwtico "nullable"
    }
    holidays_events {
        date date PK
        text locale_name PK
        text description PK
        text type
        text locale
        bool transferred
    }
    test {
        bigint id PK
        date date
        int store_nbr FK
        text family
        int onpromotion
    }
```

**Key decisions**

- **`sales.id` PK + `UNIQUE (date, store_nbr, family)`**: `id` is the Kaggle row id, which the submission file needs.
  The UNIQUE constraint enforces one row per store, family and day, so loading the same file twice fails instead of
  silently doubling sales.
- **`FOREIGN KEY store_nbr → stores`** on `sales`, `transactions` and `test`: no sales can exist for an unknown store.
- **`transactions` PK `(date, store_nbr)`**: one transaction count per store per day.
- **`oil.dcoilwtico` is nullable**: 43 weekdays have a row but no price. These are forward-filled in SQL rather than
  dropped at load time.
- **`holidays_events` PK `(date, locale_name, description)`**: `date` alone is not unique, because 31 of 312 dates have
  several events (for example, three cities celebrating on 2012-06-25). `(date, locale_name)` still has 7 duplicates.
  As a result, joining sales to holidays on `date` alone would double-count sales. Every query uses `EXISTS` or
  `DISTINCT` instead.
- `oil` and `holidays_events` have no FK to `sales`. They describe calendar days, not sales rows.

More design notes: [`docs/schema-notes.md`](docs/schema-notes.md)

## Data quality findings

From `sql/10_quality_checks.sql` (plus one issue found while inspecting forecast errors):

| Issue | Evidence | Handling |
|---|---|---|
| **Missing dates** | 4 dates have no rows at all: 25 Dec 2013–2016 (stores closed) | `features` builds a full calendar grid so that `LAG(sales, 16)` always means 16 *days*, not 16 *rows* |
| **Stores that opened late** | 8 stores have all-zero sales for 2+ months at the start. Store 52 (Manta) has zeros for 1,570 days until 2017-04-20 | `is_open` flag (date ≥ first non-zero sale). Pre-opening rows are excluded from training and from analysis averages |
| **Missing oil prices** | 486 weekend days have no row, and 43 weekdays have a `NULL` price | Forward-fill in SQL (`COUNT() OVER` to group rows + `MAX() OVER (PARTITION BY grp)`), because PostgreSQL has no `IGNORE NULLS` |
| **Unrecorded family sales** | 11 families sell 0 units nationwide for 150–368 days, mostly 2014-02 to 2015-05 | Training starts at 2015-06-01. Lags are computed on full history first, so early rows still get lags |
| **Missing promotion data** | Store 3 has `onpromotion = 0` across all 33 families on 2017-08-01 (136–405 on surrounding days), but sales are normal | Not fixed yet. Likely cause: the model associates zero promotions with closed-store days. In training, 21.7% of GROCERY I and 12.0% of BEVERAGES rows with `onpromotion = 0` have zero sales, and in 574 of those 575 rows the whole store sold nothing. The model predicts 230 and 309 units instead of ~8,200 for GROCERY I and BEVERAGES that day |
| Impossible values | 0 negative sales, 0 negative `onpromotion` | None needed |

## Analysis

| Question | SQL file | Finding |
|----------|----------|---------|
| How concentrated are sales? | `sql/21_pareto_families.sql` | **6 of 33** families = 82.6% of sales. GROCERY I alone is 32.0% |
| Is sales growth real? | `sql/20_yoy_monthly_growth.sql` | 2017 months grow −0.3% to +15.6% YoY. The large 2014–2016 swings (−23% to +83%) overlap with unrecorded families and store openings, so they are not reliable evidence of demand growth. The contribution of each was not measured |
| Which weekday sells most? | `sql/22_weekday_by_store_type.sql` | Sunday is 1.29× and Saturday 1.21× the weekly average, while Thursday is lowest (0.79×). Type A stores peak most on Sunday (1.42×) |
| Do national holidays lift sales? | `sql/23_national_holiday_effect.sql` | National holiday days average +19.7% vs. normal days. 23 Dec (Navidad-2) is +56.3% vs. the same weekday, and 1 Jan is −50.5% |
| Which families respond to promotions? | `sql/24_promotion_response.sql` | GROCERY I sells 1.43× more on promotion days, BEVERAGES 1.98×, SCHOOL AND OFFICE SUPPLIES 31× (correlation, not causal) |
| Which stores grow fastest? | `sql/25_top_growth_stores_by_cluster.sql` | Store 24 (Guayaquil) grew +65.0% from 2014 to 2016. Store 18 (Quito) is the only cluster leader that shrank (−8.3%) |
| Do oil prices drive sales? | `sql/26_oil_vs_sales.sql` | Monthly levels correlate at −0.79, but monthly % changes correlate at only 0.06. The level correlation is spurious, because both series trend |
| Paydays and the 2016 earthquake | `sql/27_payday_earthquake.sql` | The day *after* payday lifts sales +12.7% (payday itself +2.0%). After the earthquake, Manabí stores rose +59.7% in 4 weeks vs. +7.2% in the same 2015 window, a +52.5 pp effect |

![Daily sales](docs/img/01_daily_sales.png)

![Pareto of families](docs/img/02_pareto_families.png)

## Performance

PostgreSQL 16 in Docker. Each figure is the median of 9 runs on a warm cache, from `EXPLAIN ANALYZE`.
Query: daily sales for one store, one family, one year (365 of 3,000,888 rows).

| Index on `sales` | Plan | Buffers | Median time |
|---|---|---|---|
| None | Parallel Seq Scan | 27,805 | 34.8 ms |
| `(date, store_nbr, family)` | Index Scan | 3,500 | 7.9 ms |
| **`(store_nbr, family, date)`** | **Bitmap Index Scan** | **369** | **0.145 ms (~240×)** |

Column order matters. Equality columns come first and the range column (`date`) comes last, so the 365 matching
entries are contiguous in the B-tree.

A materialized view `mv_store_daily_sales` (3.0M → 91K rows) speeds up the store-level analyses:

| Query | From `sales` | From MV |
|---|---|---|
| Weekday × store type (`22`) | 222 ms | 29 ms (~7.5×) |
| Late-opening stores (quality check 3) | 138 ms | 6.8 ms (~20×) |

Full plans and trade-offs: [`docs/performance.md`](docs/performance.md)

## Leakage prevention

**Every sales-derived feature is lagged at least 16 days.** The forecast horizon is 16 days. When predicting
2017-08-31, the latest known sale is from 2017-08-15, so a feature like `lag_1` would not exist at prediction time.
A model trained with it would score well in validation and fail in production. The features are `lag_16`, `lag_21`,
`lag_28` and `mean_16_43` (`AVG() OVER (ROWS BETWEEN 43 PRECEDING AND 16 PRECEDING)`). For the last test day,
`lag_16` is exactly the last training day.

**Lags count days, not rows.** `LAG()` counts rows. Because 25 December is missing every year, a plain
`LAG(sales, 16)` would reach back 17 days around New Year. The feature view first builds a complete
calendar × store × family grid (missing days = `NULL`), so one row is always one day.

**Train/holdout is split by time, never randomly.** A random split would put 10 August in training and 9 August in
validation, letting the model see the future. The holdout is the last 16 days of training data (matching the real
horizon), and the notebook asserts that the date ranges do not overlap. After model selection, the model is
retrained on all data, including the holdout, before predicting the real test period.

**External data is lagged too.** `oil.csv` runs to 2017-08-31, so the oil price on each forecast day is in the
dataset, but it would not be known 16 days ahead. The model uses `oil_price_lag16`, the forward-filled price
16 days before the forecast date. An earlier version used the same-day price. Removing that leak did not cost
accuracy: holdout RMSLE went from 0.4007 to 0.3994 and the Kaggle score from 0.42325 to 0.41865.

**Calendar, promotion and store features are known in advance**: day of week, day of month (paydays), holiday flags,
planned promotions (given in `test.csv`), and store attributes.

## Monitoring

`notebooks/forecast.ipynb` writes holdout and test predictions to `forecast_results` (57,024 rows, with a `split`
column). `sql/50_monitoring.sql` defines a `forecast_errors` view and breaks error down by family, store type, store
and day type, always next to the baseline's error for the same slice.

![Error by family](docs/img/04_error_by_family.png)

## How to run

With the real data: do steps 1–2, then `make full` runs steps 3–5 plus the analysis and monitoring queries. It keeps
tables that are already loaded, but replaces `forecast_results` and `outputs/submission.csv`. The executed notebook
goes to `outputs/forecast_run.ipynb`. Steps 3–6 below are the manual equivalent.

1. Accept the competition rules on Kaggle, then download the data into `data/raw`:
   ```bash
   kaggle competitions download -c store-sales-time-series-forecasting -p data/raw
   unzip data/raw/store-sales-time-series-forecasting.zip -d data/raw
   ```
2. Create `.env` and set a password:
   ```bash
   cp .env.example .env
   ```
3. Start PostgreSQL. `data/raw` and `sql/` are mounted read-only into the container.
   ```bash
   docker compose up -d
   ```
4. Build the database (run in this order):
   ```bash
   for f in 01_schema 02_load 10_quality_checks 30_indexes 31_mv_store_daily_sales 40_test_table 41_features_view; do
       docker compose exec -T db psql -U grocery -d grocery -f /sql/$f.sql
   done
   ```
   Analysis queries can be run the same way, for example `-f /sql/21_pareto_families.sql`.
5. Train the model, write `forecast_results`, and create `outputs/submission.csv`:
   ```bash
   pip install -r requirements.txt
   jupyter nbconvert --to notebook --execute --inplace notebooks/forecast.ipynb
   ```
6. Monitor errors and regenerate the figures:
   ```bash
   docker compose exec -T db psql -U grocery -d grocery -f /sql/50_monitoring.sql
   python3 scripts/make_figures.py
   ```

To query from your own Python code:

```python
import os
import pandas as pd
from sqlalchemy import create_engine

engine = create_engine(
    f"postgresql+psycopg://grocery:{os.environ['POSTGRES_PASSWORD']}@localhost:5432/grocery"
)
feat = pd.read_sql("SELECT * FROM features WHERE date >= '2016-01-01'", engine)
```

Export the password first with `set -a && . ./.env && set +a`.
