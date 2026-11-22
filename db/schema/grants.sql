-- FOOD-109. Execute as a database administrator with CREATEROLE privileges.
-- In the database restored from backup, run this AFTER pg_restore.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'inspector') THEN
        CREATE ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    ELSE
        ALTER ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    END IF;
END;
$$;

GRANT ALL PRIVILEGES ON SCHEMA storozhev_food TO inspector;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA storozhev_food TO inspector;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA storozhev_food TO inspector;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA storozhev_food TO inspector;
GRANT USAGE ON SCHEMA exts TO inspector;
GRANT EXECUTE ON FUNCTION exts.uuid_generate_v4() TO inspector;
GRANT USAGE ON SCHEMA information_schema TO inspector;
GRANT USAGE ON SCHEMA pg_catalog TO inspector;
ALTER ROLE inspector SET search_path TO storozhev_food, exts, public;
