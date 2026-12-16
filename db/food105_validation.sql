\set ON_ERROR_STOP on
\encoding UTF8
\pset format unaligned
\pset fieldsep '|'
SET search_path TO storozhev_food, pg_catalog;
BEGIN;

-- BR-9.1–9.7/E.3–E.4. Фикстура без генератора. Одинаковый UUID у первой
-- позиции, ресторана и одного заказа намеренно проверяет разделение типов.
CREATE FUNCTION pg_temp.id(n integer) RETURNS uuid LANGUAGE sql IMMUTABLE
RETURN lpad(n::text,32,'0')::uuid;
INSERT INTO client VALUES (pg_temp.id(1),'food105',md5('food105'),'1001');
INSERT INTO address (address_id,street,house_number) VALUES (pg_temp.id(2),'Тестовая','5'),(pg_temp.id(3),'Тестовая','6');
INSERT INTO client_address VALUES (pg_temp.id(1),pg_temp.id(2));
INSERT INTO restaurant (restaurant_id,restaurant_name,address_id,description,work_start,work_end,
                        inn,ogrn,settlement_account,status)
VALUES (pg_temp.id(7),'Рейтинг',pg_temp.id(3),'Фикстура','08:00','22:00',
        '0123456789','1027700000001','01234567890123456789','активен');
INSERT INTO product_category VALUES (pg_temp.id(4),'Рейтинг');
INSERT INTO product (product_id,product_name,product_category_id,price,restaurant_id,status,description)
VALUES (pg_temp.id(7),'Первое',pg_temp.id(4),500,pg_temp.id(7),'доступно','Фикстура'),
       (pg_temp.id(8),'Второе',pg_temp.id(4),500,pg_temp.id(7),'доступно','Фикстура');
INSERT INTO "order" (order_id,client_id,address_id,restaurant_id,order_timestamp,order_amount,status,description)
SELECT pg_temp.id(n),pg_temp.id(1),pg_temp.id(2),pg_temp.id(7),'2026-01-01',1000,'создан','Фикстура'
FROM unnest(ARRAY[7,31,32,33,34]) n;
INSERT INTO order_structure (order_id,product_id,quantity)
SELECT pg_temp.id(n),pg_temp.id(dish),1 FROM unnest(ARRAY[7,31,32,33,34]) n CROSS JOIN unnest(ARRAY[7,8]) dish;
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;

\if :{?concurrency_setup}
    COMMIT;
\else
    CREATE TEMP TABLE food105_updates (relation_name text, entity_id uuid, previous numeric, current numeric);
    CREATE TEMP TABLE food105_results (id text PRIMARY KEY);
    CREATE FUNCTION pg_temp.log_rating_write() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
        INSERT INTO food105_updates VALUES (TG_TABLE_NAME,
            (to_jsonb(NEW)->>TG_ARGV[0])::uuid,OLD.rating,NEW.rating);
        RETURN NULL;
    END;
    $$;
    CREATE TRIGGER food105_count_product AFTER UPDATE OF rating ON product
        FOR EACH ROW EXECUTE FUNCTION pg_temp.log_rating_write('product_id');
    CREATE TRIGGER food105_count_restaurant AFTER UPDATE OF rating ON restaurant
        FOR EACH ROW EXECUTE FUNCTION pg_temp.log_rating_write('restaurant_id');

    CREATE FUNCTION pg_temp.check_rating(test_id text, expected_counts bigint[], expected_ratings numeric[])
    RETURNS void LANGUAGE plpgsql AS $$
    DECLARE
        counts bigint[];
        ratings numeric[];
    BEGIN
        SELECT ARRAY[count(*) FILTER (WHERE relation_name='product' AND entity_id=pg_temp.id(7)),
                     count(*) FILTER (WHERE relation_name='product' AND entity_id=pg_temp.id(8)),
                     count(*) FILTER (WHERE relation_name='restaurant' AND entity_id=pg_temp.id(7))]
        INTO counts FROM food105_updates;
        ratings := ARRAY[(SELECT rating FROM product WHERE product_id=pg_temp.id(7)),
                         (SELECT rating FROM product WHERE product_id=pg_temp.id(8)),
                         (SELECT rating FROM restaurant WHERE restaurant_id=pg_temp.id(7))];
        IF counts IS DISTINCT FROM expected_counts OR ratings IS DISTINCT FROM expected_ratings
           OR (SELECT count(*) FROM food105_updates)<>counts[1]+counts[2]+counts[3]
        THEN RAISE EXCEPTION 'FAIL %, обновления % / %, рейтинги % / %',
             test_id, counts, expected_counts, ratings, expected_ratings; END IF;
        INSERT INTO food105_results VALUES (test_id);
        RAISE NOTICE 'FOOD105|%|PASS|UPDATE %|ratings %', test_id, counts, ratings;
        DELETE FROM food105_updates;
    END;
    $$;

    INSERT INTO review (review_id,client_id,review_timestamp,entity_id,entity_type,order_id,description,rating)
    VALUES (pg_temp.id(41),pg_temp.id(1),localtimestamp,pg_temp.id(7),'блюдо',pg_temp.id(7),'Три',3),
           (pg_temp.id(42),pg_temp.id(1),localtimestamp,pg_temp.id(7),'блюдо',pg_temp.id(31),'Четыре',4),
           (pg_temp.id(43),pg_temp.id(1),localtimestamp,pg_temp.id(7),'блюдо',pg_temp.id(32),'Пять',5);
    SELECT pg_temp.check_rating('R01',ARRAY[3,0,0]::bigint[],ARRAY[4,NULL,NULL]::numeric[]);
    DELETE FROM review WHERE review_id=pg_temp.id(41);
    SELECT pg_temp.check_rating('R02',ARRAY[1,0,0]::bigint[],ARRAY[4.50,NULL,NULL]);
    UPDATE review SET rating=3.01 WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R03',ARRAY[1,0,0]::bigint[],ARRAY[4.01,NULL,NULL]);
    UPDATE review SET description='Новый текст' WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R04',ARRAY[0,0,0]::bigint[],ARRAY[4.01,NULL,NULL]);
    UPDATE review SET photo_url='https://foodexpress.example/review.jpg' WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R05',ARRAY[0,0,0]::bigint[],ARRAY[4.01,NULL,NULL]);
    UPDATE review SET rating=rating,entity_id=entity_id,entity_type=entity_type WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R06',ARRAY[0,0,0]::bigint[],ARRAY[4.01,NULL,NULL]);
    UPDATE review SET entity_id=pg_temp.id(8) WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R07',ARRAY[1,1,0]::bigint[],ARRAY[5,3.01,NULL]);
    UPDATE review SET entity_type='ресторан',entity_id=pg_temp.id(7),rating=4.30 WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R08',ARRAY[0,1,1]::bigint[],ARRAY[5,NULL,4.30]);

    INSERT INTO review (review_id,client_id,review_timestamp,entity_id,entity_type,order_id,description,rating)
    VALUES (pg_temp.id(44),pg_temp.id(1),localtimestamp,pg_temp.id(7),'заказ',pg_temp.id(7),'Заказ',1);
    SELECT pg_temp.check_rating('R09',ARRAY[0,0,0]::bigint[],ARRAY[5,NULL,4.30]);
    UPDATE review SET rating=2 WHERE review_id=pg_temp.id(44);
    SELECT pg_temp.check_rating('R10',ARRAY[0,0,0]::bigint[],ARRAY[5,NULL,4.30]);
    DELETE FROM review WHERE review_id=pg_temp.id(44);
    SELECT pg_temp.check_rating('R11',ARRAY[0,0,0]::bigint[],ARRAY[5,NULL,4.30]);

    UPDATE review SET entity_type='заказ',entity_id=order_id WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R12',ARRAY[0,0,1]::bigint[],ARRAY[5,NULL,NULL]::numeric[]);
    UPDATE review SET entity_type='блюдо',entity_id=pg_temp.id(8) WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R13',ARRAY[0,1,0]::bigint[],ARRAY[5,4.30,NULL]);
    UPDATE review SET entity_type='заказ',entity_id=order_id WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R14',ARRAY[0,1,0]::bigint[],ARRAY[5,NULL,NULL]::numeric[]);
    UPDATE review SET entity_type='ресторан',entity_id=pg_temp.id(7) WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R15',ARRAY[0,0,1]::bigint[],ARRAY[5,NULL,4.30]);
    DELETE FROM review WHERE review_id=pg_temp.id(42);
    SELECT pg_temp.check_rating('R16',ARRAY[0,0,1]::bigint[],ARRAY[5,NULL,NULL]::numeric[]);
    DELETE FROM review WHERE review_id=pg_temp.id(43);
    SELECT pg_temp.check_rating('E.4',ARRAY[1,0,0]::bigint[],ARRAY[NULL,NULL,NULL]::numeric[]);

    INSERT INTO review (review_id,client_id,review_timestamp,entity_id,entity_type,order_id,description,rating)
    VALUES (pg_temp.id(41),pg_temp.id(1),localtimestamp,pg_temp.id(7),'блюдо',pg_temp.id(7),'Блюдо',5);
    SELECT pg_temp.check_rating('E.3',ARRAY[1,0,0]::bigint[],ARRAY[5,NULL,NULL]::numeric[]);
    INSERT INTO review (review_id,client_id,review_timestamp,entity_id,entity_type,order_id,description,rating)
    VALUES (pg_temp.id(42),pg_temp.id(1),localtimestamp,pg_temp.id(7),'ресторан',pg_temp.id(31),'Ресторан',4);
    SELECT pg_temp.check_rating('R19',ARRAY[0,0,1]::bigint[],ARRAY[5,NULL,4]::numeric[]);
    -- UUID совпадает; меняется только тип цели.
    UPDATE review SET entity_type='ресторан' WHERE review_id=pg_temp.id(41);
    SELECT pg_temp.check_rating('R21',ARRAY[1,0,1]::bigint[],ARRAY[NULL,NULL,4.50]);
    UPDATE review SET entity_type='блюдо' WHERE review_id=pg_temp.id(41);
    SELECT pg_temp.check_rating('R22',ARRAY[1,0,1]::bigint[],ARRAY[5,NULL,4]::numeric[]);

    SET CONSTRAINTS ALL IMMEDIATE;
    SET CONSTRAINTS ALL DEFERRED;
    CALL erase_test_data();
    SET CONSTRAINTS ALL IMMEDIATE;
    SELECT pg_temp.check_rating('R20',ARRAY[1,0,1]::bigint[],ARRAY[NULL,NULL,NULL]::numeric[]);
    DO $$ BEGIN
        IF EXISTS (SELECT 1 FROM review) OR EXISTS (SELECT 1 FROM product) OR EXISTS (SELECT 1 FROM restaurant)
           OR EXISTS (SELECT 1 FROM "order") OR (SELECT count(*) FROM food105_results)<>22
        THEN RAISE EXCEPTION 'FOOD-105 очистка или неполный набор'; END IF;
    END $$;
    SELECT 'FOOD105','PASS',count(*) FROM food105_results;
    ROLLBACK;
\endif
