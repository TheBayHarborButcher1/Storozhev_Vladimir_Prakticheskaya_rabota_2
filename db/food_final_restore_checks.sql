\set ON_ERROR_STOP on
\encoding UTF8
SET search_path TO storozhev_food, pg_catalog;
BEGIN;
CALL erase_test_data();
CALL insert_test_data(10);
CREATE TEMP TABLE final_orders AS SELECT * FROM "order";
CREATE TEMP TABLE final_positions AS SELECT * FROM order_structure;
DO $$
DECLARE
    target record;
    current_price numeric;
    old_rating numeric;
    new_rating numeric;
    expected_mean numeric;
BEGIN
    SELECT r.review_id,r.entity_id,r.rating,p.price INTO STRICT target
    FROM review r JOIN product p ON p.product_id=r.entity_id
    WHERE r.entity_type='блюдо' ORDER BY r.review_id LIMIT 1;
    UPDATE product SET price=price+10 WHERE product_id=target.entity_id RETURNING price INTO current_price;
    IF current_price<>target.price+10 OR NOT EXISTS (
        SELECT 1 FROM order_structure WHERE product_id=target.entity_id AND unit_price=target.price
    ) THEN RAISE EXCEPTION 'FAIL историческая цена сгенерированного заказа'; END IF;

    CALL insert_test_data(1);
    IF EXISTS(SELECT * FROM final_orders EXCEPT ALL SELECT * FROM "order")
       OR EXISTS(SELECT * FROM final_positions EXCEPT ALL SELECT * FROM order_structure)
       OR EXISTS(
           SELECT 1 FROM final_orders o JOIN (
               SELECT order_id,round(sum(quantity*unit_price),2) AS base
               FROM order_structure GROUP BY order_id
           ) items USING (order_id) WHERE o.order_amount<>items.base
       )
    THEN RAISE EXCEPTION 'FAIL история после изменения меню и повторного вызова'; END IF;
    RAISE NOTICE 'RESTORE-HISTORY|PASS|старые заказы и позиции равны по EXCEPT ALL после изменения цены и новой партии';

    old_rating := target.rating;
    new_rating := CASE WHEN old_rating=5 THEN 1 ELSE 5 END;
    SELECT round((sum(rating)-old_rating+new_rating)/count(*),2) INTO expected_mean
    FROM review WHERE entity_type='блюдо' AND entity_id=target.entity_id;
    UPDATE review SET rating=new_rating WHERE review_id=target.review_id;
    IF (SELECT rating FROM product WHERE product_id=target.entity_id) IS DISTINCT FROM expected_mean
    THEN RAISE EXCEPTION 'FAIL rating_change под inspector'; END IF;
    RAISE NOTICE 'RESTORE-RATING-UPDATE|PASS|оценка % → %, проверенное среднее %',old_rating,new_rating,expected_mean;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
ROLLBACK;
