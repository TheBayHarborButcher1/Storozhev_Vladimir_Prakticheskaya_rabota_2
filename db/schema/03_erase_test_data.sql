-- FOOD-103: order of DELETE operations respects foreign keys.
-- Invoke CALL storozhev_food.erase_test_data(); in the intended database only.
CREATE OR REPLACE PROCEDURE storozhev_food.erase_test_data()
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
BEGIN
    -- All statements are atomic with the CALL. Deferred integrity checks
    -- on orders are evaluated when the whole transaction commits.
    DELETE FROM review;
    DELETE FROM payment;
    DELETE FROM order_structure;
    DELETE FROM courier_pay;
    DELETE FROM "order";
    DELETE FROM product;
    DELETE FROM restaurant;
    DELETE FROM client_address;
    DELETE FROM address;
    DELETE FROM product_category;
    DELETE FROM courier;
    DELETE FROM client;
END;
$$;
