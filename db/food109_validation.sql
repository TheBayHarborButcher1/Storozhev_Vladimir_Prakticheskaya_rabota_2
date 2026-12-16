\set ON_ERROR_STOP on
\encoding UTF8
\pset format unaligned
\pset fieldsep '|'
\if :{?set_role}
    SET ROLE inspector;
\endif
SET search_path TO storozhev_food, pg_catalog;
BEGIN;
CREATE TEMP TABLE food109_results (id text PRIMARY KEY, actual text);
CREATE FUNCTION pg_temp.ok(test_id text, matches boolean, actual text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF matches IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %: %', test_id, actual; END IF;
    INSERT INTO food109_results VALUES (test_id,actual);
END;
$$;

\if :{?set_role}
    SELECT pg_temp.ok('G.0',current_user='inspector' AND session_user<>current_user,
        'SET ROLE inspector, права выполнения');
\else
    SELECT pg_temp.ok('G.0',session_user='inspector' AND current_user=session_user,
        'реальное подключение inspector, session_user = inspector');
\endif
SELECT pg_temp.ok('G.1',has_schema_privilege('storozhev_food','CREATE')
    AND has_schema_privilege('storozhev_food','USAGE'), 'CREATE + USAGE');

SELECT pg_temp.ok('G.2',count(*)=12 AND bool_and(
    has_table_privilege(c.oid,'SELECT') AND has_table_privilege(c.oid,'INSERT')
    AND has_table_privilege(c.oid,'UPDATE') AND has_table_privilege(c.oid,'DELETE')
    AND NOT has_table_privilege(c.oid,'TRUNCATE') AND NOT has_table_privilege(c.oid,'TRIGGER')),
    '12 таблиц: SELECT INSERT UPDATE DELETE; без TRUNCATE/TRIGGER')
FROM pg_class c WHERE c.relnamespace='storozhev_food'::regnamespace AND c.relkind='r';
SELECT pg_temp.ok('G.3',count(*)=12 AND has_schema_privilege('information_schema','USAGE'),
    'information_schema: 12 базовых таблиц') FROM information_schema.tables
WHERE table_schema='storozhev_food' AND table_type='BASE TABLE';
SELECT pg_temp.ok('G.4',count(*)=12 AND has_schema_privilege('pg_catalog','USAGE'),
    'pg_catalog: 12 таблиц') FROM pg_catalog.pg_tables WHERE schemaname='storozhev_food';
SELECT pg_temp.ok('G.5a',has_schema_privilege('exts','USAGE')
    AND has_function_privilege('exts.uuid_generate_v4()','EXECUTE')
    AND substr(exts.uuid_generate_v4()::text,15,1)='4', 'exts: вызов UUID v4');
SELECT pg_temp.ok('G.5b',count(*)>0 AND bool_and(has_function_privilege(p.oid,'EXECUTE')),
    'EXECUTE всех процедур и функций схемы')
FROM pg_proc p WHERE p.pronamespace='storozhev_food'::regnamespace;

CALL erase_test_data();
CALL insert_test_data(10);
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SELECT pg_temp.ok('G.5c',(SELECT count(*) FROM client)=10 AND (SELECT count(*) FROM restaurant)=10
    AND (SELECT count(*) FROM "order")=50 AND (SELECT count(*) FROM review)=50
    AND (SELECT count(*) FROM courier_pay)=60,
    'erase_test_data + insert_test_data(10): 10 клиентов, 50 заказов, 50 отзывов, 60 начислений');

CREATE TEMP TABLE food109_pay_before AS SELECT * FROM courier_pay;
CALL courier_salary();
SELECT pg_temp.ok('G.5d', (SELECT count(*) FROM courier_pay)=60 AND NOT EXISTS (
    SELECT * FROM food109_pay_before EXCEPT ALL SELECT * FROM courier_pay),
    'courier_salary сохранила 60 совпадающих начислений');

DO $$
DECLARE
    matches boolean;
BEGIN
    BEGIN
        -- Все 10 ресторанов получают одно имя только внутри этой подтранзакции.
        UPDATE restaurant SET restaurant_name='FOOD109 одинаковые названия';
        WITH RECURSIVE expected AS (
            SELECT r.restaurant_id, r.restaurant_name, coalesce(sum(o.total_amount),0) AS total_amount,
                   coalesce(avg(o.total_amount),0) AS avg_amount
            FROM restaurant r LEFT JOIN "order" o ON o.restaurant_id=r.restaurant_id AND o.status='доставлен'
            GROUP BY r.restaurant_id
        ), ranked_products AS (
            SELECT o.restaurant_id,p.product_name,
                   rank() OVER (PARTITION BY o.restaurant_id ORDER BY sum(s.quantity) DESC) AS place
            FROM "order" o JOIN order_structure s USING (order_id) JOIN product p USING (product_id)
            WHERE o.status='доставлен' GROUP BY o.restaurant_id,p.product_id
        ), ranked_users AS (
            SELECT o.restaurant_id,c.login,
                   rank() OVER (PARTITION BY o.restaurant_id ORDER BY count(*) DESC) AS place
            FROM "order" o JOIN client c USING (client_id)
            WHERE o.status='доставлен' GROUP BY o.restaurant_id,c.client_id
        ), actual AS MATERIALIZED (
            SELECT s.*, row_number() OVER (PARTITION BY restaurant_name,total_amount,avg_amount) AS slot
            FROM get_statistic() s
        ), sizes AS (
            SELECT restaurant_name,total_amount,avg_amount,count(*) AS slots
            FROM actual GROUP BY 1,2,3
        ), pairs AS (
            SELECT a.restaurant_name,a.total_amount,a.avg_amount,a.slot,e.restaurant_id
            FROM actual a JOIN expected e USING (restaurant_name,total_amount,avg_amount)
            WHERE (EXISTS (SELECT 1 FROM ranked_products
                    WHERE restaurant_id=e.restaurant_id AND place=1 AND product_name=a.best_product_name)
                   OR (e.total_amount=0 AND a.best_product_name IS NULL))
              AND (EXISTS (SELECT 1 FROM ranked_users
                    WHERE restaurant_id=e.restaurant_id AND place=1 AND login=a.best_user)
                   OR (e.total_amount=0 AND a.best_user IS NULL))
        ), matched (restaurant_name,total_amount,avg_amount,slot,used) AS (
            SELECT restaurant_name,total_amount,avg_amount,0::bigint,ARRAY[]::uuid[] FROM sizes
            UNION ALL
            SELECT m.restaurant_name,m.total_amount,m.avg_amount,p.slot,m.used||p.restaurant_id
            FROM matched m JOIN pairs p USING (restaurant_name,total_amount,avg_amount)
            WHERE p.slot=m.slot+1 AND NOT p.restaurant_id=ANY(m.used)
        )
        SELECT (SELECT count(*) FROM actual)=10 AND NOT EXISTS (
            (SELECT restaurant_name,total_amount,avg_amount FROM actual
             EXCEPT ALL SELECT restaurant_name,total_amount,avg_amount FROM expected)
            UNION ALL
            (SELECT restaurant_name,total_amount,avg_amount FROM expected
             EXCEPT ALL SELECT restaurant_name,total_amount,avg_amount FROM actual)
        ) AND NOT EXISTS (
            SELECT 1 FROM sizes s WHERE NOT EXISTS (
                SELECT 1 FROM matched m WHERE (m.restaurant_name,m.total_amount,m.avg_amount,m.slot)=
                    (s.restaurant_name,s.total_amount,s.avg_amount,s.slots))
        ) INTO matches;
        IF matches IS DISTINCT FROM true THEN RAISE EXCEPTION 'G.5e: неверная статистика'; END IF;
        RAISE SQLSTATE 'P1060';
    EXCEPTION WHEN SQLSTATE 'P1060' THEN NULL;
    END;
    PERFORM pg_temp.ok('G.5e',true,
        'get_statistic: 10 одноимённых ресторанов, мультимножество сумм и допустимые лидеры совпали');
END;
$$;
SELECT pg_temp.ok('G.5f', (SELECT count(*) FROM how_much_money)>0
    AND (SELECT sum(sum_with_commission) FROM how_much_money)=
        (SELECT sum(total_amount) FROM "order" WHERE status='доставлен')
    AND NOT EXISTS (SELECT 1 FROM how_much_money WHERE net_profit<>commission-courier_pay),
    'how_much_money: строки доступны, итоги доставок и чистая прибыль совпали');

SELECT restaurant_id AS chosen_restaurant FROM restaurant ORDER BY restaurant_id LIMIT 1 \gset
SELECT product_category_id AS chosen_category FROM product_category ORDER BY product_category_id LIMIT 1 \gset
CALL add_product(p_restaurant_id=>:'chosen_restaurant',p_product_category_id=>:'chosen_category',
    p_name=>'FOOD109 E.1',p_price=>123.45,p_rating=>NULL,p_status=>'доступно',p_description=>'Проверка прав');
SELECT pg_temp.ok('G.5g',(SELECT count(*) FROM product)=51 AND EXISTS (
    SELECT 1 FROM product WHERE product_name='FOOD109 E.1' AND price=123.45 AND rating IS NULL
        AND photo_url IS NULL AND substr(product_id::text,15,1)='4'),
    'add_product: +1, атрибуты и UUID верны');

DO $$
DECLARE
    candidate record;
    inserted_id uuid;
    old_average numeric;
    expected_average numeric;
    got_state text;
    got_constraint text;
BEGIN
    SELECT o.order_id,o.client_id,o.order_amount,s.product_id INTO STRICT candidate
    FROM "order" o JOIN order_structure s USING (order_id)
    WHERE o.status='доставлен' AND NOT EXISTS (
        SELECT 1 FROM review r WHERE r.order_id=o.order_id AND r.entity_type='блюдо' AND r.entity_id=s.product_id)
    ORDER BY o.order_id,s.product_id LIMIT 1;

    SELECT round(avg(rating),2),round((coalesce(sum(rating),0)+5)/(count(*)+1),2)
    INTO old_average,expected_average FROM review WHERE entity_type='блюдо' AND entity_id=candidate.product_id;
    INSERT INTO review (client_id,review_timestamp,entity_id,entity_type,order_id,description,rating)
    VALUES (candidate.client_id,localtimestamp,candidate.product_id,'блюдо',candidate.order_id,'FOOD109 рейтинг',5)
    RETURNING review_id INTO inserted_id;
    PERFORM pg_temp.ok('G.5h',(SELECT rating FROM product WHERE product_id=candidate.product_id)
        IS NOT DISTINCT FROM expected_average, 'INSERT отзыва под inspector пересчитал рейтинг');
    DELETE FROM review WHERE review_id=inserted_id;
    PERFORM pg_temp.ok('G.5i',(SELECT rating FROM product WHERE product_id=candidate.product_id)
        IS NOT DISTINCT FROM old_average, 'DELETE отзыва восстановил прежнее среднее');

    BEGIN
        UPDATE "order" SET order_amount=order_amount+1 WHERE order_id=candidate.order_id;
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE SQLSTATE 'P1090';
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS got_state=RETURNED_SQLSTATE, got_constraint=CONSTRAINT_NAME;
    END;
    -- У доставленного заказа есть платежи: проверка суммы платежа предшествует сверке позиций.
    PERFORM pg_temp.ok('G.5j',(got_state,got_constraint)=('23514','payment_matches_order_total')
        AND (SELECT order_amount FROM "order" WHERE order_id=candidate.order_id)=candidate.order_amount,
        'FOOD-101: 23514 payment_matches_order_total и откат');
END;
$$;

CREATE TEMP TABLE food109_before AS SELECT 'product' AS relation_name,to_jsonb(p) AS row_data FROM product p
UNION ALL SELECT 'restaurant',to_jsonb(r) FROM restaurant r
UNION ALL SELECT 'courier_pay',to_jsonb(c) FROM courier_pay c
UNION ALL SELECT 'review',to_jsonb(r) FROM review r;
CALL insert_test_data(2);
SET CONSTRAINTS ALL IMMEDIATE;
SET CONSTRAINTS ALL DEFERRED;
SELECT pg_temp.ok('G.5k',(SELECT count(*) FROM client)=12 AND (SELECT count(*) FROM "order")=60
    AND NOT EXISTS (SELECT * FROM food109_before EXCEPT ALL (
        SELECT 'product',to_jsonb(p) FROM product p
        UNION ALL SELECT 'restaurant',to_jsonb(r) FROM restaurant r
        UNION ALL SELECT 'courier_pay',to_jsonb(c) FROM courier_pay c
        UNION ALL SELECT 'review',to_jsonb(r) FROM review r)),
    'повторная генерация: прежние товары, рестораны, отзывы и выплаты сохранены');
CALL erase_test_data();
SET CONSTRAINTS ALL IMMEDIATE;
SELECT pg_temp.ok('G.5l',NOT EXISTS (SELECT 1 FROM client UNION ALL SELECT 1 FROM restaurant
    UNION ALL SELECT 1 FROM product UNION ALL SELECT 1 FROM "order" UNION ALL SELECT 1 FROM order_structure
    UNION ALL SELECT 1 FROM payment UNION ALL SELECT 1 FROM courier_pay UNION ALL SELECT 1 FROM review
    UNION ALL SELECT 1 FROM courier UNION ALL SELECT 1 FROM address UNION ALL SELECT 1 FROM client_address
    UNION ALL SELECT 1 FROM product_category), 'cleanup очистил 12 таблиц');
SELECT 'FOOD109',id,'PASS',actual FROM food109_results ORDER BY id;
SELECT 'FOOD109','PASS',count(*) FROM food109_results;
ROLLBACK;
\if :{?set_role}
    RESET ROLE;
\endif
