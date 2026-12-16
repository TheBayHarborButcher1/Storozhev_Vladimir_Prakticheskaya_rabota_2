\set ON_ERROR_STOP on
\encoding UTF8
SET search_path TO storozhev_food, pg_catalog;

-- Run after generation on a clean dataset, before salary recalculation.
SELECT jsonb_build_object('dishes', count(*), 'min', min(price), 'max', max(price),
    'avg', round(avg(price),2)) AS menu FROM product;
WITH baskets AS (
    SELECT o.order_id, o.total_amount, o.status, count(s.product_id) AS lines,
           sum(s.quantity) AS units, max(s.quantity) AS max_line_qty,
           round(sum(s.quantity*s.unit_price),2) AS base,
           bool_and(p.price=s.unit_price) AS price_match
    FROM "order" o JOIN order_structure s USING(order_id) JOIN product p USING(product_id)
    GROUP BY o.order_id
)
SELECT jsonb_build_object('orders',count(*), 'min',min(total_amount), 'max',max(total_amount),
    'avg',round(avg(total_amount),2),
    'p50',percentile_disc(0.5) WITHIN GROUP(ORDER BY total_amount),
    'p95',percentile_disc(0.95) WITHIN GROUP(ORDER BY total_amount),
    'lines_min',min(lines),'lines_max',max(lines),'units_min',min(units),'units_max',max(units),
    'line_qty_max',max(max_line_qty),'delivered',count(*) FILTER(WHERE status='доставлен'),
    'matching_prices',count(*) FILTER(WHERE price_match),
    'matching_base',count(*) FILTER(WHERE base=(SELECT order_amount FROM "order" o WHERE o.order_id=baskets.order_id))) AS baskets
FROM baskets;

WITH by_day AS (
    SELECT courier_id,order_timestamp::date AS work_day,count(*) AS deliveries,sum(commission) AS commissions
    FROM "order" WHERE status='доставлен' GROUP BY 1,2
), by_month AS (
    SELECT courier_id,extract(year FROM work_day) AS year,extract(month FROM work_day) AS month,
           sum(deliveries) AS deliveries,sum(commissions) AS commissions,
           count(*) AS days,max(deliveries) AS busiest_day
    FROM by_day GROUP BY 1,2,3
), all_pay AS (
    SELECT p.*,coalesce(b.deliveries,0) AS deliveries,coalesce(b.commissions,0) AS commissions,
           coalesce(b.days,0) AS days,coalesce(b.busiest_day,0) AS busiest_day
    FROM courier_pay p LEFT JOIN by_month b USING(courier_id,year,month)
)
SELECT jsonb_build_object('payments',count(*),'zero',count(*) FILTER (WHERE amount=0),
    'min',min(amount),'max',max(amount),'avg',round(avg(amount),2),
    'p50',percentile_cont(0.50) WITHIN GROUP(ORDER BY amount),
    'p95',percentile_disc(0.95) WITHIN GROUP(ORDER BY amount),
    'positive',count(*) FILTER(WHERE amount>0),
    'positive_min',min(amount) FILTER(WHERE amount>0),'positive_max',max(amount) FILTER(WHERE amount>0),
    'positive_avg',round(avg(amount) FILTER(WHERE amount>0),2),
    'positive_p50',percentile_cont(0.50) WITHIN GROUP(ORDER BY amount) FILTER(WHERE amount>0),
    'positive_p95',percentile_disc(0.95) WITHIN GROUP(ORDER BY amount) FILTER(WHERE amount>0),
    'max_month_deliveries',max(deliveries),'max_day_deliveries',max(busiest_day),
    'max_month_commissions',max(commissions),'active_days_max',max(days),
    'coefficients',array_agg(DISTINCT coefficient_used ORDER BY coefficient_used),
    'formula_mismatches',count(*) FILTER(WHERE amount<>round(commissions*coefficient_used,2)),
    'busiest_months',(SELECT jsonb_agg(to_jsonb(t)) FROM
     (SELECT year,month,deliveries,commissions,days,busiest_day,coefficient_used,amount
      FROM all_pay ORDER BY deliveries DESC, amount DESC LIMIT 3) t)) AS wages
FROM all_pay;