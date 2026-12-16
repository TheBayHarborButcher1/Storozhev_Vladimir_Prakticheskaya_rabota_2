-- FOOD-106. Денежные показатели рассчитываются на уровне заказов.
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
    SELECT order_id, restaurant_id, client_id, total_amount
    FROM "order"
    WHERE status = 'доставлен'
),
user_stats AS (
    SELECT counts.restaurant_id,
           sum(counts.subtotal) AS total_amount,
           sum(counts.subtotal) / sum(counts.order_count) AS avg_amount,
           array_agg(c.login ORDER BY counts.order_count DESC) AS candidates,
           cardinality(array_positions(array_agg(counts.order_count),max(counts.order_count))) AS tied
    FROM (
        SELECT restaurant_id, client_id, count(*) AS order_count, sum(total_amount) AS subtotal
        FROM delivered GROUP BY restaurant_id, client_id
    ) counts JOIN client c USING (client_id)
    GROUP BY counts.restaurant_id
),
top_products AS (
    SELECT counts.restaurant_id,
           array_agg(p.product_name ORDER BY counts.qty DESC) AS candidates,
           cardinality(array_positions(array_agg(counts.qty),max(counts.qty))) AS tied
    FROM (
        SELECT d.restaurant_id,os.product_id,sum(os.quantity) AS qty
        FROM delivered d JOIN order_structure os USING (order_id)
        GROUP BY d.restaurant_id,os.product_id
    ) counts JOIN product p USING (product_id)
    GROUP BY counts.restaurant_id
)
-- Только первые tied элементов имеют максимальный показатель.
SELECT r.restaurant_name,
       p.candidates[CASE WHEN p.tied > 1
           THEN 1 + floor(random() * p.tied)::integer ELSE 1 END] AS best_product_name,
       coalesce(u.total_amount, 0) AS total_amount,
       coalesce(u.avg_amount, 0) AS avg_amount,
       u.candidates[CASE WHEN u.tied > 1
           THEN 1 + floor(random() * u.tied)::integer ELSE 1 END] AS best_user
FROM restaurant r
LEFT JOIN top_products p ON p.restaurant_id = r.restaurant_id
LEFT JOIN user_stats u ON u.restaurant_id = r.restaurant_id;
$$;
