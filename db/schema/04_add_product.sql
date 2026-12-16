-- FOOD-104: all product attributes except product_id; names support template E.1.
CREATE OR REPLACE PROCEDURE storozhev_food.add_product(
    IN p_restaurant_id uuid,
    IN p_product_category_id uuid,
    IN p_name varchar,
    IN p_price numeric,
    IN p_rating numeric,
    IN p_status storozhev_food.product_status,
    IN p_description text,
    IN p_photo_url text DEFAULT NULL
)
LANGUAGE sql
SET search_path TO pg_catalog, storozhev_food
AS $$
    INSERT INTO product (product_name, product_category_id, price, restaurant_id,
                         photo_url, rating, status, description)
    VALUES (p_name, p_product_category_id, p_price, p_restaurant_id,
            p_photo_url, p_rating, p_status, p_description);
$$;
