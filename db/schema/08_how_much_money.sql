-- FOOD-108: months generated through a recursive CTE (BR-11.9).
CREATE OR REPLACE VIEW storozhev_food.how_much_money AS
WITH RECURSIVE delivered_by_month AS (
    SELECT date_trunc('month', o.order_timestamp)::date AS month_start,
           sum(o.order_amount)::numeric AS sum_no_commission,
           sum(o.total_amount)::numeric AS sum_with_commission
    FROM storozhev_food."order" o
    WHERE o.status = 'доставлен'
    GROUP BY 1
),
bounds AS (
    SELECT min(month_start) AS first_month, max(month_start) AS last_month
    FROM delivered_by_month
),
months(month_start) AS (
    SELECT first_month FROM bounds WHERE first_month IS NOT NULL
    UNION ALL
    SELECT (m.month_start + interval '1 month')::date
    FROM months m CROSS JOIN bounds b
    WHERE m.month_start < b.last_month
),
courier_pay_by_month AS (
    SELECT make_date(cp.year, cp.month, 1) AS month_start,
           sum(cp.amount)::numeric AS courier_pay
    FROM storozhev_food.courier_pay cp
    GROUP BY 1
),
monthly AS (
    SELECT m.month_start,
           coalesce(dbm.sum_no_commission, 0)::numeric AS sum_no_commission,
           coalesce(dbm.sum_with_commission, 0)::numeric AS sum_with_commission,
           (coalesce(dbm.sum_with_commission, 0)
             - coalesce(dbm.sum_no_commission, 0))::numeric AS commission,
           coalesce(cpm.courier_pay, 0)::numeric AS courier_pay
    FROM months m
    LEFT JOIN delivered_by_month dbm ON dbm.month_start = m.month_start
    LEFT JOIN courier_pay_by_month cpm ON cpm.month_start = m.month_start
),
with_previous AS (
    SELECT monthly.*,
           lag(commission) OVER (ORDER BY month_start)::numeric AS prev_commission
    FROM monthly
)
SELECT to_char(month_start, 'YYYY-MM')::text AS year_month,
       sum_no_commission,
       sum_with_commission,
       commission,
       prev_commission,
       (commission - prev_commission)::numeric AS commission_diff,
       courier_pay,
       (commission - courier_pay)::numeric AS net_profit
FROM with_previous;
