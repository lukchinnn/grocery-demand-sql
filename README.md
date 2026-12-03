# Grocery Demand Forecasting on PostgreSQL

[![pipeline](https://github.com/lukchinnn/grocery-demand-sql/actions/workflows/pipeline.yml/badge.svg)](https://github.com/lukchinnn/grocery-demand-sql/actions/workflows/pipeline.yml)

Predicts daily unit sales 16 days ahead for every product family in the 54 stores of Corporación Favorita, an
Ecuadorian grocery chain: 1,782 time series built from 3 million rows of
[Kaggle data](https://www.kaggle.com/competitions/store-sales-time-series-forecasting) (2013–2017).
Data checks, feature engineering and error analysis are written in SQL on PostgreSQL. Python only reads the
finished features, trains the model and writes the forecasts back to the database.

- **27% lower forecast error** than the best simple baseline on a 16-day holdout (RMSLE 0.550 → 0.399).
  Kaggle score: 0.41865.
- **SQL data-quality checks** found missing dates, 8 stores that opened late, missing oil prices and months of
  unrecorded sales. Each one is handled before training.
- **A composite index** cut a typical lookup on the 3-million-row sales table from 34.8 ms to 0.145 ms (~240×).
- **No look-ahead leakage:** every feature uses only data available 16 days before the forecast date, and the
  holdout is split by time.

**Stack:** PostgreSQL 16 · Docker Compose · Python (pandas, scikit-learn, Jupyter) · Make · GitHub Actions

**SQL:** window functions (LAG, moving averages, forward-fill) · `generate_series` calendar grid · composite keys
and constraints · `EXPLAIN ANALYZE` and index design · materialized views · `FILTER` and `ROLLUP` aggregation

**Contents:** [Results](#results) · [How it works](#how-it-works) · [Schema](#schema) ·
[Data quality](#data-quality) · [Analysis](#analysis) · [Performance](#performance) ·
[Leakage prevention](#leakage-prevention) · [Error analysis](#error-analysis) ·
[Limitations](#limitations-and-next-steps) · [How to run](#how-to-run)

## Results

The model was scored on the last 16 days of the training data (2017-07-31 to 2017-08-15, 28,512 store-family-days),
which it never saw during training.
**RMSLE** is the competition metric: it measures relative error, and lower is better.
**MAE** is the average error in units sold per store, family and day.

| Method                                   | RMSLE     | MAE      |
|------------------------------------------|-----------|----------|
| Seasonal naive: same weekday 3 weeks ago | 0.633     | 92.7     |
| Rolling mean of days 16–43 before        | 0.550     | 99.0     |
| **HistGradientBoosting**                 | **0.399** | **69.8** |

**Kaggle:** RMSLE 0.41865 on the hidden test period (2017-08-16 to 2017-08-31), after retraining on all training
data. That ranked 477 of 929 teams on the public leaderboard on 3 Dec 2026, in the middle of the table
(median score 0.41702).
This project focuses on the SQL pipeline and on sound evaluation, not on leaderboard tuning.

What the errors show:

- **Totals hide daily errors.** Overall bias is only +2.4%, but daily bias ranges from −10.2% (1 Aug) to
  +20.9% (13 Aug). Over- and under-forecasts cancel out in the total.
- **Two families cause about half of the error in units.** BEVERAGES (25.7%) and GROCERY I (23.6%) have low
  relative error (RMSLE 0.26 and 0.21), but they sell so much that their misses dominate. For stock levels, they
  matter most.
- **Seasonal spikes are the main weakness.** SCHOOL AND OFFICE SUPPLIES has the worst RMSLE (0.685) and is
  under-forecast by 69%. In store 44, back-to-school demand jumps from at most 19 units a day in June–July to
  87–740 during the holdout, and no feature encodes the school calendar. The baseline does even worse here (1.879).

![Actual vs. forecast for three series on the holdout](docs/img/03_actual_vs_forecast.png)

*Grey area: the 16-day holdout. The drop on 1 Aug in the middle chart comes from missing promotion data, see
[A data problem that broke one forecast](#a-data-problem-that-broke-one-forecast).*

## How it works

```
Kaggle CSVs → PostgreSQL (Docker) → quality checks → features view
            → Python model → forecast_results table → error analysis in SQL
```

| Step | What happens | File |
|---|---|---|
| 1. Load | Load 5 CSV files into tables with keys and constraints | `sql/01_schema.sql`, `sql/02_load.sql` |
| 2. Check | Find missing dates, late-opening stores, missing prices, unrecorded sales | `sql/10_quality_checks.sql` |
| 3. Explore | Answer 8 business questions | `sql/20_*.sql` … `sql/27_*.sql` |
| 4. Speed up | Composite index and a materialized view | `sql/30_indexes.sql`, `sql/31_mv_store_daily_sales.sql` |
| 5. Features | Calendar grid, 16-day lags, holiday flags, lagged oil price | `sql/40_test_table.sql`, `sql/41_features_view.sql` |
| 6. Model | Baselines, gradient boosting, metrics, forecasts written back, Kaggle file | `notebooks/forecast.ipynb` |
| 7. Error analysis | Error by family, store type and day type, next to the baseline | `sql/50_monitoring.sql` |

Keeping the data work in SQL keeps it next to the data, and any SQL client or BI tool can reuse the same
`features` view. Supporting files: `Makefile` runs everything, `scripts/make_sample_data.py` builds the demo data,
`scripts/make_figures.py` draws the figures in this README, and `.github/workflows/pipeline.yml` is the CI.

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

- **`sales`: `id` primary key plus `UNIQUE (date, store_nbr, family)`.** `id` is the Kaggle row id, which the
  submission file needs. The UNIQUE constraint allows one row per store, family and day, so loading the same file
  twice fails instead of silently doubling sales.
- **Foreign keys to `stores`** on `sales`, `transactions` and `test`: no sales can exist for an unknown store.
- **`transactions`: primary key `(date, store_nbr)`**, one transaction count per store per day.
- **`oil.dcoilwtico` is nullable.** 43 weekdays have a row but no price; they are filled in SQL rather than dropped.
- **`holidays_events`: primary key `(date, locale_name, description)`.** `date` alone is not unique: 31 of 312
  dates have several events, such as three cities celebrating on 2012-06-25. Joining sales to holidays on `date`
  alone would therefore double-count sales, so every query uses `EXISTS` or `DISTINCT` instead.
- `oil` and `holidays_events` have no foreign key to `sales`: they describe calendar days, not sales rows.

More detail: [`docs/schema-notes.md`](docs/schema-notes.md)

## Data quality

Found by `sql/10_quality_checks.sql`:

| Issue | Evidence | Handling |
|---|---|---|
| **Missing dates** | No rows at all on 25 Dec 2013–2016 (stores closed) | The features view builds a full calendar grid, so `LAG(sales, 16)` always means 16 days, not 16 rows |
| **Stores that opened late** | 8 stores sell nothing for 2+ months at the start; store 52 for 1,570 days | An `is_open` flag (on or after the first sale) removes pre-opening rows from training and averages |
| **Missing oil prices** | 486 weekend days have no row; 43 weekdays have a `NULL` price | Forward-filled in SQL with a running `COUNT() OVER` (PostgreSQL has no `IGNORE NULLS`) |
| **Unrecorded sales** | 11 families sell 0 units nationwide for 150–368 days, mostly 2014-02 to 2015-05 | Training starts at 2015-06-01; lags are computed on the full history first |
| Impossible values | No negative sales or promotion counts | None needed |

### A data problem that broke one forecast

On 2017-08-01, store 3 reports `onpromotion = 0` for all 33 families, against 136–405 promoted items on the
surrounding days, yet its sales that day are normal. The promotions were most likely not recorded.

The model most likely reads this as a closed store. In training, rows with no promotions in GROCERY I or
BEVERAGES often have zero sales (21.7% and 12.0% of them), and in 574 of those 575 rows the whole store sold
nothing that day. As a result, the model predicts 230 and 309 units for GROCERY I and BEVERAGES instead of about
8,200 each. This is not fixed yet: a check for store-days with zero promotions in every family would catch it.

## Analysis

| Question | SQL file | Finding |
|---|---|---|
| How concentrated are sales? | `sql/21_pareto_families.sql` | **6 of 33** families make 82.6% of sales; GROCERY I alone 32.0% |
| Is sales growth real? | `sql/20_yoy_monthly_growth.sql` | 2017 months grow −0.3% to +15.6% year over year. Earlier swings (−23% to +83%) coincide with unrecorded sales and new stores, so they are not evidence of demand growth |
| Which weekday sells most? | `sql/22_weekday_by_store_type.sql` | Sunday (1.29× the weekly average) and Saturday (1.21×); Thursday is lowest (0.79×) |
| Do national holidays lift sales? | `sql/23_national_holiday_effect.sql` | National holiday days average +19.7% vs. normal days; 23 Dec +56.3%, while 1 Jan is −50.5% |
| Which families respond to promotions? | `sql/24_promotion_response.sql` | On promotion days GROCERY I sells 1.43× more, BEVERAGES 1.98× (correlation, not causation) |
| Which stores grow fastest? | `sql/25_top_growth_stores_by_cluster.sql` | Store 24 (Guayaquil) grew 65.0% from 2014 to 2016; store 18 (Quito) is the only cluster leader that shrank (−8.3%) |
| Do oil prices drive sales? | `sql/26_oil_vs_sales.sql` | Monthly levels correlate at −0.79, but monthly changes only at 0.06: the first is spurious, because both series trend |
| Do paydays and the 2016 earthquake matter? | `sql/27_payday_earthquake.sql` | The day *after* payday sells 12.7% more. After the earthquake, stores in Manabí, the worst-hit province, rose 59.7% in 4 weeks vs. 7.2% in the same weeks of 2015 |

![Total daily sales 2013–2017, with national holidays and the 2016 earthquake marked](docs/img/01_daily_sales.png)

![Pareto chart of product families by share of sales](docs/img/02_pareto_families.png)

## Performance

Query: daily sales of one store and one family for one year (365 of 3,000,888 rows). PostgreSQL 16 in Docker;
each time is the median of 9 runs on a warm cache, from `EXPLAIN ANALYZE`.

| Index on `sales` | Plan | Pages accessed | Median time |
|---|---|---|---|
| None | Parallel Seq Scan | 27,805 | 34.8 ms |
| `(date, store_nbr, family)` | Index Scan | 3,500 | 7.9 ms |
| **`(store_nbr, family, date)`** | **Bitmap Index Scan** | **369** | **0.145 ms (~240×)** |

Column order matters: the columns filtered with `=` come first and the date range comes last, so the 365 matching
entries sit next to each other in the index.

A materialized view, `mv_store_daily_sales`, stores one row per store and day (3.0M → 91K rows) and speeds up the
store-level analyses (median of 7 runs):

| Query | From `sales` | From the materialized view |
|---|---|---|
| Weekday × store type (`22`) | 222 ms | 29 ms (~7.5×) |
| Late-opening stores (quality check 3) | 138 ms | 6.8 ms (~20×) |

Query plans and trade-offs: [`docs/performance.md`](docs/performance.md)

## Leakage prevention

A forecast is only honest if the model never uses information that would not exist at prediction time.

- **Every sales feature is lagged at least 16 days.** When predicting 2017-08-31, the latest known sales are from
  2017-08-15, so a feature like yesterday's sales (`lag_1`) would not exist yet. The model uses `lag_16`, `lag_21`,
  `lag_28` and `mean_16_43`, the average of days 16 to 43 before.
- **Lags count days, not rows.** SQL's `LAG()` counts rows, and 25 December is missing every year, so a plain
  `LAG(sales, 16)` would reach back 17 days around New Year. The features view first builds a complete
  calendar × store × family grid with empty days as `NULL`, so one row is always one day.
- **The holdout is split by time, never randomly.** A random split would put 10 August in training and 9 August in
  the holdout, letting the model see the future. The notebook checks that the two periods do not overlap.
- **External data is lagged too.** `oil.csv` includes the forecast period, but those prices would not be known
  16 days ahead, so the model uses the oil price from 16 days earlier. An earlier version used the same-day price;
  removing that leak did not cost accuracy (holdout RMSLE 0.4007 → 0.3994, Kaggle 0.42325 → 0.41865).
- **Everything else is known in advance:** day of week, day of month (paydays), holidays, planned promotions
  (given in `test.csv`) and store attributes.

## Error analysis

The notebook writes holdout and test forecasts to the `forecast_results` table (57,024 rows). `sql/50_monitoring.sql`
breaks the holdout error down by family, store type, store and day type, always next to the baseline's error for
the same slice, so it shows where the model learned something and where it did not.

![Holdout RMSLE by product family, model vs. baseline](docs/img/04_error_by_family.png)

## Limitations and next steps

- **One evaluation window.** All holdout numbers come from a single 16-day window, which includes back-to-school.
  A rolling backtest over several windows would show how stable the 27% gain is.
- **No school-calendar feature.** The largest relative misses are seasonal spikes that 16-day lags cannot see.
- **Missing promotions are not repaired** (see [above](#a-data-problem-that-broke-one-forecast)).
- **Fixed hyperparameters.** The model settings are fixed in the notebook; the repository has no tuning step.
- **One run at a time.** `forecast_results` is replaced on every run, so errors cannot yet be tracked over time.

## How to run

### Quick demo (no Kaggle account)

```bash
make demo        # synthetic data → PostgreSQL → every SQL file → model → error analysis
make demo-down   # remove the demo database
```

Needs Docker with Compose v2, `make`, and Python with `venv` (tested on 3.10 and 3.12). It takes about a minute, plus the first
download of the PostgreSQL image and Python packages. The demo uses its own database on port 5433, so it never
touches a real one.

> **Every result in this README comes from the real Kaggle data.** The demo runs on invented data
> (3 stores × 5 families × 2 years), so its numbers say nothing about forecast quality.

The demo data ([`scripts/make_sample_data.py`](scripts/make_sample_data.py)) contains the same kinds of problems
as the real data (missing 25 December, a late-opening store, missing oil prices, unrecorded sales, missing
promotions), so the quality checks have something to find. Analyses that need 2014–2015 data return empty or
`NULL` results. GitHub Actions runs `make demo` on every push: the badge means every SQL file and notebook cell
ran without errors, not that the forecasts are accurate.

### Full run with the Kaggle data

1. Accept the competition rules on Kaggle, set up a [Kaggle API token](https://www.kaggle.com/docs/api), and
   download the data:
   ```bash
   kaggle competitions download -c store-sales-time-series-forecasting -p data/raw
   unzip data/raw/store-sales-time-series-forecasting.zip -d data/raw
   ```
2. Create `.env` and set a database password:
   ```bash
   cp .env.example .env
   ```
3. Run the whole pipeline (about 2 minutes):
   ```bash
   make full
   python3 scripts/make_figures.py   # optional: redraw the README figures
   ```
   Tables that are already loaded are kept. `forecast_results` and `outputs/submission.csv` are replaced, and the
   executed notebook is saved to `outputs/forecast_run.ipynb`.

<details>
<summary>Manual steps (without <code>make</code>)</summary>

```bash
docker compose up -d --wait
for f in 01_schema 02_load 10_quality_checks 30_indexes 31_mv_store_daily_sales 40_test_table 41_features_view; do
    docker compose exec -T db psql -U grocery -d grocery -v ON_ERROR_STOP=1 -f /sql/$f.sql || break
done
pip install -r requirements.txt
jupyter nbconvert --to notebook --execute --inplace notebooks/forecast.ipynb
docker compose exec -T db psql -U grocery -d grocery -f /sql/50_monitoring.sql
```

Analysis queries run the same way, for example `-f /sql/21_pareto_families.sql`.
</details>

## License

Code: [MIT](LICENSE). The Kaggle data is not included in this repository; it is subject to the competition rules.
