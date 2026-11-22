-- FOOD-106: one pass through delivered orders, then aggregate the materialized set.
-- Random ordering implements the documented random tie-break.
CREATE OR REPLACE FUNCTION storozhev_food.get_statistic()
RETURNS TABLE (
    restaurant_name varchar,
    best_product_name varchar,
    total_amount numeric,
    avg_amount numeric,
    best_user varchar
)
LANGUAGE sql VOLATILE
SET search_path TO pg_catalog, storozhev_food
AS $$
WITH delivered AS MATERIALIZED (
    SELECT o.order_id, o.restaurant_id, o.client_id, o.total_amount
    FROM "order" o
    WHERE o.status = 'доставлен'
),
restaurant_totals AS (
    SELECT d.restaurant_id,
           sum(d.total_amount) AS total_amount,
           avg(d.total_amount) AS avg_amount
    FROM delivered d GROUP BY d.restaurant_id
),
product_counts AS (
    SELECT d.restaurant_id, os.product_id, sum(os.quantity) AS qty
    FROM delivered d
    JOIN order_structure os ON os.order_id = d.order_id
    GROUP BY d.restaurant_id, os.product_id
),
best_products AS (
    SELECT DISTINCT ON (pc.restaurant_id)
           pc.restaurant_id, p.product_name
    FROM product_counts pc
    JOIN product p ON p.product_id = pc.product_id
    ORDER BY pc.restaurant_id, pc.qty DESC, random()
),
user_counts AS (
    SELECT d.restaurant_id, d.client_id, count(*) AS order_count
    FROM delivered d GROUP BY d.restaurant_id, d.client_id
),
best_users AS (
    SELECT DISTINCT ON (uc.restaurant_id)
           uc.restaurant_id, c.login
    FROM user_counts uc
    JOIN client c ON c.client_id = uc.client_id
    ORDER BY uc.restaurant_id, uc.order_count DESC, random()
)
SELECT r.restaurant_name,
       bp.product_name AS best_product_name,
       coalesce(rt.total_amount, 0)::numeric AS total_amount,
       coalesce(rt.avg_amount, 0)::numeric AS avg_amount,
       bu.login AS best_user
FROM restaurant r
LEFT JOIN restaurant_totals rt ON rt.restaurant_id = r.restaurant_id
LEFT JOIN best_products bp ON bp.restaurant_id = r.restaurant_id
LEFT JOIN best_users bu ON bu.restaurant_id = r.restaurant_id;
$$;
