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
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM restaurant WHERE restaurant_id = p_restaurant_id) THEN
        RAISE EXCEPTION 'Ресторан с ID % не существует', p_restaurant_id
            USING ERRCODE = '23503';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM product_category
                   WHERE product_category_id = p_product_category_id) THEN
        RAISE EXCEPTION 'Категория блюда с ID % не существует', p_product_category_id
            USING ERRCODE = '23503';
    END IF;
    IF p_price IS NULL OR p_price = 'NaN'::numeric OR p_price < 0 THEN
        RAISE EXCEPTION 'Цена блюда должна быть неотрицательной и конечной'
            USING ERRCODE = '23514';
    END IF;
    -- Remaining mandatory fields and value ranges are enforced by product constraints.
    INSERT INTO product (product_id, product_name, product_category_id, price,
                         restaurant_id, photo_url, rating, status, description)
    VALUES (exts.uuid_generate_v4(), p_name, p_product_category_id, p_price,
            p_restaurant_id, p_photo_url, p_rating, p_status, p_description);
END;
$$;
