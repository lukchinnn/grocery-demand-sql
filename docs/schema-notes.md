# Schema and forecasting design notes

## Schema design notes

### PRIMARY KEY of `holidays_events`

This table uses **`PRIMARY KEY (date, locale_name, description)`** (a composite key).

No single column identifies a row uniquely, because **one date can have several events**: several cities can
celebrate their founding on the same day, or a national holiday can have both a bridge day (Bridge) and an extra
day off (Additional) on the same date. This is normal, not bad data, so the key has to combine several columns.

Tested with `holidays_events.csv`: all 350 rows load with no duplicate keys.
A side benefit: if `02_load.sql` is run twice by mistake, `COPY` fails instead of silently loading duplicates.

### Why `PRIMARY KEY (date)` does not work

A primary key on `date` requires every date to be unique, but the real data has **31 dates (out of 312) with more
than one row**, for example:

```
2012-06-25,Holiday,Regional,Imbabura,Provincializacion de Imbabura,False
2012-06-25,Holiday,Local,Latacunga,Cantonizacion de Latacunga,False
2012-06-25,Holiday,Local,Machala,Fundacion de Machala,False
2012-12-24,Bridge,National,Ecuador,Puente Navidad,False
2012-12-24,Additional,National,Ecuador,Navidad-1,False
```

With `PRIMARY KEY (date)`, the `COPY` in `sql/02_load.sql` stops immediately with
`duplicate key value violates unique constraint`, and the table stays empty.

`(date, locale_name)` does not work either: it still has 7 duplicate pairs, such as `2012-12-24` + `Ecuador`.

**Chosen key and alternative**

- `PRIMARY KEY (date, locale_name, description)` ← used; no duplicates in the current data
- Or add a surrogate key `id BIGSERIAL PRIMARY KEY` (then `COPY` must list the columns explicitly)

**Watch out when joining:** joining `sales` to `holidays_events` on `date` alone can double-count sales rows on
dates with several events. Filter by `locale` / `locale_name` to match the store's city first, or reduce holidays
to one row per date before the join.

## 16-day sales forecast

| Step | File |
|---|---|
| Load test.csv | `sql/40_test_table.sql` |
| VIEW `features` (lags ≥ 16 days, holidays, oil price lagged 16 days) | `sql/41_features_view.sql` |
| Holdout → baselines → model → metrics → write results to the DB → Kaggle submission file | `notebooks/forecast.ipynb` |
| Error monitoring | `sql/50_monitoring.sql` |

Results on the holdout (the last 16 days of training data: 2017-07-31 to 2017-08-15):

| | RMSLE | MAE |
|---|---|---|
| Baseline `lag_21` | 0.633 | 92.7 |
| Baseline `mean_16_43` (best baseline) | 0.550 | 99.0 |
| **HistGradientBoosting (`log1p`)** | **0.399** | **69.8** |

The model beats the best baseline by **27%** (RMSLE). Kaggle leaderboard score: **0.41865**.
All predictions are stored in the `forecast_results` table.

```bash
docker compose exec -T db psql -U grocery -d grocery -f /sql/40_test_table.sql
docker compose exec -T db psql -U grocery -d grocery -f /sql/41_features_view.sql
jupyter nbconvert --to notebook --execute --inplace notebooks/forecast.ipynb
```
