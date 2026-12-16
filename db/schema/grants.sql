-- FOOD-109. Выполнить после создания всех объектов в целевой базе от роли,
-- которая может создавать роли и выдавать указанные права на объекты.
BEGIN;
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'inspector') THEN
        CREATE ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    END IF;
END;
$$;

GRANT ALL PRIVILEGES ON SCHEMA storozhev_food TO inspector;
GRANT SELECT ON ALL TABLES IN SCHEMA storozhev_food TO inspector;
GRANT INSERT, UPDATE, DELETE ON TABLE
    storozhev_food.address, storozhev_food.client, storozhev_food.client_address,
    storozhev_food.courier, storozhev_food.courier_pay, storozhev_food."order",
    storozhev_food.order_structure, storozhev_food.payment, storozhev_food.product,
    storozhev_food.product_category, storozhev_food.restaurant, storozhev_food.review
TO inspector;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA storozhev_food TO inspector;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA storozhev_food TO inspector;
GRANT USAGE ON SCHEMA exts TO inspector;
GRANT EXECUTE ON FUNCTION exts.uuid_generate_v4() TO inspector;
GRANT USAGE ON SCHEMA information_schema TO inspector;
GRANT USAGE ON SCHEMA pg_catalog TO inspector;
COMMIT;
