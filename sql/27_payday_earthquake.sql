-- =====================================================================
-- 27 | How much do paydays and the 2016 earthquake affect sales?
-- Technique: tag date ranges + compare with a normal period
-- =====================================================================
-- From the Kaggle data description:
--   * Public-sector wages are paid every two weeks: on the 15th and the last day of the month
--   * A magnitude 7.8 earthquake struck on 16 Apr 2016; people donated water and essentials, affecting sales for weeks


-- ---------------------------------------------------------------------
-- 27a. Paydays
--   Tag days: the 15th, or date = last day of the month (date_trunc of next month - 1 day)
--   Also tag the day after, because people often shop once the money arrives
--   Compare with other days on the same weekday (removes the weekend effect), then average
--   1 Jan is excluded (most stores closed, sales near 0), because it is the "day after payday" for 31 Dec
-- ---------------------------------------------------------------------
\echo '== 27a. payday effect =='
WITH daily AS (
    SELECT date, sum(sales) AS total_sales
    FROM sales
    WHERE NOT (extract(month FROM date) = 1 AND extract(day FROM date) = 1)
    GROUP BY date
),
tagged AS (
    SELECT date,
           total_sales,
           extract(dow FROM date) AS dow,
           CASE
               WHEN extract(day FROM date) = 15
                 OR date = (date_trunc('month', date) + interval '1 month - 1 day')::date
                    THEN 'payday'
               WHEN extract(day FROM date) = 16
                 OR extract(day FROM date) = 1
                    THEN 'day after payday'
               ELSE 'other'
           END AS day_kind
    FROM daily
),
dow_baseline AS (
    -- normal-day average by weekday and by year (removes the growth trend)
    SELECT extract(year FROM date) AS yr, dow, avg(total_sales) AS baseline
    FROM tagged
    WHERE day_kind = 'other'
    GROUP BY 1, 2
)
SELECT t.day_kind,
       count(*)                                                   AS days,
       round(avg(100.0 * (t.total_sales / b.baseline - 1))::numeric, 1) AS avg_lift_vs_same_weekday_pct
FROM tagged t
JOIN dow_baseline b ON b.yr = extract(year FROM t.date) AND b.dow = t.dow
GROUP BY t.day_kind
ORDER BY t.day_kind;


-- ---------------------------------------------------------------------
-- 27b. Earthquake of 16 Apr 2016
--   Before : 4 weeks before  2016-03-19 .. 2016-04-15
--   After  : 4 weeks after   2016-04-16 .. 2016-05-13
--   Exactly 28 days each -> every weekday appears 4 times, no weekday bias
--   Stores in Manabi province (the epicentre) vs. everywhere else
--   Compared with the same windows in 2015 to separate the normal seasonal change
-- ---------------------------------------------------------------------
\echo '== 27b. earthquake 2016-04-16: 4 weeks before vs after =='
WITH s AS (
    SELECT CASE WHEN st.state = 'Manabi' THEN 'Manabi (epicentre)' ELSE 'other provinces' END AS region,
           sa.date,
           sa.sales
    FROM sales sa
    JOIN stores st USING (store_nbr)
),
windows AS (
    SELECT region,
           sum(sales) FILTER (WHERE date BETWEEN '2016-03-19' AND '2016-04-15') / 28 AS before_2016,
           sum(sales) FILTER (WHERE date BETWEEN '2016-04-16' AND '2016-05-13') / 28 AS after_2016,
           sum(sales) FILTER (WHERE date BETWEEN '2015-03-21' AND '2015-04-17') / 28 AS before_2015,
           sum(sales) FILTER (WHERE date BETWEEN '2015-04-18' AND '2015-05-15') / 28 AS after_2015
    FROM s
    GROUP BY region
)
SELECT region,
       round(before_2016::numeric, 0)                             AS avg_daily_before,
       round(after_2016::numeric, 0)                              AS avg_daily_after,
       round((100 * (after_2016 / before_2016 - 1))::numeric, 1)  AS change_2016_pct,
       round((100 * (after_2015 / before_2015 - 1))::numeric, 1)  AS same_window_2015_pct,  -- normal seasonal change
       round((100 * ((after_2016 / before_2016) - (after_2015 / before_2015)))::numeric, 1)
                                                                  AS earthquake_effect_pp
FROM windows
ORDER BY region;

\echo '== 27c. earthquake: which families moved most (all stores) =='
WITH f AS (
    SELECT family,
           sum(sales) FILTER (WHERE date BETWEEN '2016-03-19' AND '2016-04-15') AS before,
           sum(sales) FILTER (WHERE date BETWEEN '2016-04-16' AND '2016-05-13') AS after
    FROM sales
    GROUP BY family
)
SELECT family,
       round(before::numeric, 0)                          AS sales_4w_before,
       round(after::numeric, 0)                           AS sales_4w_after,
       round((100 * (after / NULLIF(before, 0) - 1))::numeric, 1) AS change_pct
FROM f
ORDER BY change_pct DESC NULLS LAST
LIMIT 10;
