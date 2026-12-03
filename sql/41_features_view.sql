-- =====================================================================
-- 41 | VIEW features for the sales forecasting model
-- =====================================================================
-- Horizon = 16 days -> every feature derived from sales must be lagged at least 16 days
-- When predicting 16 days ahead, the latest known sales are from the last training day
-- (lag_1 is impossible: yesterday's sales do not exist yet in the future)
--
-- Three details:
-- 1) Build a complete grid (calendar x store x family) before LAG
--    LAG(sales, 16) counts rows, not days. 25 Dec is missing every year,
--    so a LAG directly on sales would make lag_16 span 17 real days around New Year.
--    With a 25 Dec row added (sales = NULL), 1 row = exactly 1 day
-- 2) Include the test rows (2017-08-16 .. 08-31, sales = NULL) so test rows get lags from training data
-- 3) Add holiday flags (transferred handled per Kaggle rules), the oil price (forward-filled, lagged 16 days),
--    and is_open (FALSE = before the store opened; not used for training)
-- =====================================================================

DROP VIEW IF EXISTS features;

CREATE VIEW features AS
WITH calendar AS (
    SELECT d::date AS date
    FROM generate_series('2013-01-01'::date, '2017-08-31'::date, interval '1 day') AS d
),
series AS (                                    -- 54 stores x 33 families = 1,782 series
    SELECT st.store_nbr, f.family
    FROM stores st
    CROSS JOIN (SELECT DISTINCT family FROM sales) f
),
grid AS (
    SELECT se.store_nbr, se.family, c.date,
           s.id AS train_id,
           t.id AS test_id,
           s.sales,                                            -- NULL = 25 Dec or a test row
           COALESCE(s.onpromotion, t.onpromotion, 0) AS onpromotion
    FROM series se
    CROSS JOIN calendar c
    LEFT JOIN sales s ON s.store_nbr = se.store_nbr AND s.family = se.family AND s.date = c.date
    LEFT JOIN test  t ON t.store_nbr = se.store_nbr AND t.family = se.family AND t.date = c.date
),
oil_filled AS (                                 -- forward-fill, same as 26_oil_vs_sales.sql
    SELECT date, max(dcoilwtico) OVER (PARTITION BY grp) AS oil_price
    FROM (SELECT c.date, o.dcoilwtico,
                 count(o.dcoilwtico) OVER (ORDER BY c.date) AS grp
          FROM calendar c LEFT JOIN oil o USING (date)) x
),
holiday AS (                                    -- actual days off: excludes transferred, Work Day, Event
    SELECT DISTINCT date, locale, locale_name
    FROM holidays_events
    WHERE type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
),
opened AS (
    SELECT store_nbr, min(date) AS first_sale_date
    FROM sales WHERE sales > 0
    GROUP BY store_nbr
)
SELECT g.store_nbr,
       g.family,
       g.date,
       g.train_id,
       g.test_id,
       g.sales,
       g.onpromotion,
       EXTRACT(DOW FROM g.date)::int AS dow,
       EXTRACT(DAY FROM g.date)::int AS day_of_month,          -- paydays: the 15th and month end
       LAG(g.sales, 16) OVER w AS lag_16,
       LAG(g.sales, 21) OVER w AS lag_21,
       LAG(g.sales, 28) OVER w AS lag_28,
       AVG(g.sales) OVER (w ROWS BETWEEN 43 PRECEDING AND 16 PRECEDING) AS mean_16_43,
       EXISTS (SELECT 1 FROM holiday h
               WHERE h.date = g.date AND h.locale = 'National')              AS is_national_holiday,
       EXISTS (SELECT 1 FROM holiday h
               WHERE h.date = g.date
                 AND ((h.locale = 'Regional' AND h.locale_name = st.state)
                   OR (h.locale = 'Local'    AND h.locale_name = st.city)))  AS is_local_holiday,
       o.oil_price AS oil_price_lag16,                        -- price 16 days earlier: known at forecast time
       st.type    AS store_type,
       st.cluster,
       g.date >= op.first_sale_date AS is_open
FROM grid g
JOIN stores st      USING (store_nbr)
JOIN opened op      USING (store_nbr)
LEFT JOIN oil_filled o ON o.date = g.date - 16               -- never the forecast day's own price
WINDOW w AS (PARTITION BY g.store_nbr, g.family ORDER BY g.date);
