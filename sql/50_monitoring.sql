-- =====================================================================
-- 50_monitoring.sql | Monitoring forecast error with SQL
-- Question: where is error high? (1) which family (2) which store type (3) on holidays or not
-- Uses the holdout (split = 'holdout', 2017-07-31 .. 2017-08-15) because it has actual sales to compare
-- Source: forecast_results, written by notebooks/forecast.ipynb
-- Run:  docker compose exec -T db psql -U grocery -d grocery -f /sql/50_monitoring.sql
-- =====================================================================
--
-- Metrics used in every query
--   rmsle    = sqrt(avg( (ln(1+pred) - ln(1+actual))^2 ))   relative error (the Kaggle metric)
--   mae      = avg(|pred - actual|)                            error in units
--   bias_pct = sum(pred - actual) / sum(actual)                positive = over-forecast, negative = under-forecast
--   rmsle_baseline = RMSLE of the mean_16_43 baseline on the same slice
--     If the model loses to the baseline on a slice, it learned something wrong there, not just "hard to predict"
-- =====================================================================


-- ---------------------------------------------------------------------
-- Base VIEW: 1 row = 1 store x 1 family x 1 day, with errors and holiday type
-- JOIN stores for the store's type / city / state
-- Holidays follow the same rules as 41_features_view.sql:
--   * transferred = TRUE  -> the holiday was moved to another day = a normal day
--     (in the holdout: 2017-08-10 Primer Grito de Independencia was moved to 2017-08-11)
--   * Local / Regional count only for stores in that city / province
--   * EXISTS instead of a plain JOIN, so rows are not duplicated on dates with several events
-- ---------------------------------------------------------------------
CREATE OR REPLACE VIEW forecast_errors AS
WITH holiday AS (
    SELECT DISTINCT date, locale, locale_name
    FROM holidays_events
    WHERE type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
)
SELECT f.date,
       f.store_nbr,
       f.family,
       st.type  AS store_type,
       st.cluster,
       st.city,
       st.state,
       f.actual,
       f.pred_model,
       f.pred_mean,
       ln(1 + f.pred_model) - ln(1 + f.actual) AS log_err,
       ln(1 + f.pred_mean)  - ln(1 + f.actual) AS log_err_baseline,
       f.pred_model - f.actual                 AS err,
       CASE
           WHEN EXISTS (SELECT 1 FROM holiday h
                        WHERE h.date = f.date AND h.locale = 'National')                  THEN 'national holiday'
           WHEN EXISTS (SELECT 1 FROM holiday h
                        WHERE h.date = f.date
                          AND ((h.locale = 'Regional' AND h.locale_name = st.state)
                            OR (h.locale = 'Local'    AND h.locale_name = st.city)))      THEN 'local holiday'
           ELSE 'normal day'
       END AS day_kind
FROM forecast_results f
JOIN stores st ON st.store_nbr = f.store_nbr
WHERE f.split = 'holdout';


-- ---------------------------------------------------------------------
-- 0. Overall (the reference line for every table below)
-- ---------------------------------------------------------------------
\echo '== 0. overall =='
SELECT count(*)                                              AS rows,
       round(sqrt(avg(log_err ^ 2))::numeric, 4)             AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 4)    AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                      AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)     AS bias_pct
FROM forecast_errors;


-- ---------------------------------------------------------------------
-- 1. Error by product family
--    Sorted by RMSLE (relative), with MAE and share of error alongside, because they say different things:
--      high RMSLE = large error relative to volume (often small, volatile families)
--      high share_of_abs_error = the families causing the most units of stock-outs / overstock
-- ---------------------------------------------------------------------
\echo '== 1. error by family (top 10 by RMSLE) =='
SELECT family,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / NULLIF(sum(actual), 0))::numeric, 1)    AS bias_pct,
       round((100 * sum(abs(err)) / sum(sum(abs(err))) OVER ())::numeric, 1) AS share_of_abs_error_pct
FROM forecast_errors
GROUP BY family
ORDER BY rmsle DESC
LIMIT 10;

\echo '== 1b. error by family (top 5 by share of absolute error) =='
SELECT family,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / NULLIF(sum(actual), 0))::numeric, 1)    AS bias_pct,
       round((100 * sum(abs(err)) / sum(sum(abs(err))) OVER ())::numeric, 1) AS share_of_abs_error_pct
FROM forecast_errors
GROUP BY family
ORDER BY share_of_abs_error_pct DESC
LIMIT 5;


-- ---------------------------------------------------------------------
-- 2. Error by store type (stores.type A-E)
--    avg_daily_sales_per_series shows store size, to see whether error relates to size
-- ---------------------------------------------------------------------
\echo '== 2. error by store type =='
SELECT store_type,
       count(DISTINCT store_nbr)                                       AS stores,
       round(avg(actual)::numeric, 1)                                  AS avg_daily_sales_per_series,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY store_type
ORDER BY rmsle DESC;

\echo '== 2b. worst 5 stores =='
SELECT store_nbr, store_type, city,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY store_nbr, store_type, city
ORDER BY rmsle DESC
LIMIT 5;


-- ---------------------------------------------------------------------
-- 3. Error on holidays vs. normal days
--    Warning: the holdout has only 16 days: 1 national holiday (08-11) and local holidays
--    on 2 days in a few stores -> few samples; read as a signal, not a conclusion
-- ---------------------------------------------------------------------
\echo '== 3. error by day kind =='
SELECT day_kind,
       count(DISTINCT date)                                            AS days,
       count(DISTINCT store_nbr)                                       AS stores,
       count(*)                                                        AS rows,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY day_kind
ORDER BY rmsle DESC;

-- 3b. Error by date: does the holiday really stand out from other days?
--     Also checks the transferred rule: 08-10 (moved = normal day) vs 08-11 (actual holiday)
\echo '== 3b. error by date =='
SELECT date,
       to_char(date, 'Dy')                                             AS dow,
       max(day_kind) FILTER (WHERE day_kind <> 'normal day')           AS holiday_in_some_store,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(avg(abs(err))::numeric, 1)                                AS mae,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY date
ORDER BY date;


-- ---------------------------------------------------------------------
-- 4. Three dimensions combined: worst (store type x family) groups
--    Groups with very low total sales (< 100 units in 16 days) are excluded because RMSLE of small groups swings easily
-- ---------------------------------------------------------------------
\echo '== 4. worst store type x family (min 100 units sold) =='
SELECT store_type,
       family,
       round(sum(actual)::numeric, 0)                                  AS units_sold,
       round(sqrt(avg(log_err ^ 2))::numeric, 3)                       AS rmsle,
       round(sqrt(avg(log_err_baseline ^ 2))::numeric, 3)              AS rmsle_baseline,
       round((100 * sum(err) / sum(actual))::numeric, 1)               AS bias_pct
FROM forecast_errors
GROUP BY store_type, family
HAVING sum(actual) >= 100
ORDER BY rmsle DESC
LIMIT 10;
