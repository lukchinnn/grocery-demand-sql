-- =====================================================================
-- 23 | How much do national holidays change sales?
-- Technique: JOIN holidays with correct handling of transferred
-- =====================================================================
-- Rules from the Kaggle data description:
--   * type='Holiday' with transferred = TRUE -> moved to another day; this day is a normal day, do not count
--   * type='Transfer'                        -> the day the holiday was moved to; count it
--   * type='Bridge' / 'Additional'           -> extra days off; count them
--   * type='Work Day'                        -> a Saturday worked to make up for a bridge day; not a holiday
--   * type='Event'                           -> an event (e.g. earthquake, World Cup); not a holiday
--   * Only locale = 'National' (city/province holidays do not affect every store)
--
-- Measure: compare a holiday's total sales with the average of non-holiday days on the same weekday
-- within +/-28 days (removes weekday and seasonal effects) -> lift_pct
-- Use EXISTS / DISTINCT instead of a plain JOIN so sales rows are not double-counted on dates with several events

WITH national_holiday AS (
    SELECT DISTINCT date,
           first_value(description) OVER (PARTITION BY date ORDER BY type, description) AS description
    FROM holidays_events
    WHERE locale = 'National'
      AND type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
),
daily AS (
    SELECT date, sum(sales) AS total_sales
    FROM sales
    GROUP BY date
),
daily_flag AS (
    SELECT d.*,
           EXISTS (SELECT 1 FROM national_holiday h WHERE h.date = d.date) AS is_holiday
    FROM daily d
),
holiday_vs_baseline AS (
    SELECT h.date,
           h.description,
           hd.total_sales,
           (SELECT avg(n.total_sales)
            FROM daily_flag n
            WHERE NOT n.is_holiday
              AND extract(dow FROM n.date) = extract(dow FROM h.date)
              AND n.date BETWEEN h.date - 28 AND h.date + 28) AS baseline
    FROM national_holiday h
    JOIN daily hd ON hd.date = h.date          -- days the stores were closed (25 Dec) have no data and drop out
)
-- Result per holiday (averaged over all years)
SELECT regexp_replace(description, '^(Traslado|Puente) ', '') AS holiday,
       count(*)                                                AS days,
       round(avg(100.0 * (total_sales / baseline - 1))::numeric, 1) AS avg_lift_pct
FROM holiday_vs_baseline
GROUP BY 1
ORDER BY avg_lift_pct DESC;

-- All national holidays vs. normal days
WITH national_holiday AS (
    SELECT DISTINCT date
    FROM holidays_events
    WHERE locale = 'National'
      AND type IN ('Holiday', 'Transfer', 'Bridge', 'Additional')
      AND transferred = FALSE
),
daily AS (
    SELECT date, sum(sales) AS total_sales FROM sales GROUP BY date
)
SELECT CASE WHEN h.date IS NULL THEN 'normal day' ELSE 'national holiday' END AS day_kind,
       count(*)                          AS days,
       round(avg(d.total_sales)::numeric, 0) AS avg_daily_sales
FROM daily d
LEFT JOIN national_holiday h ON h.date = d.date
GROUP BY 1;
