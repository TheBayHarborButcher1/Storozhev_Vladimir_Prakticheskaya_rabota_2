\set ON_ERROR_STOP on
\encoding UTF8
\pset format unaligned
\pset fieldsep '|'
SET search_path TO storozhev_food, pg_catalog;
BEGIN;
CREATE TEMP TABLE food106_checks (id text PRIMARY KEY, detail text);
CREATE FUNCTION pg_temp.ok(test_id text, good boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF good IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %: %',test_id,detail; END IF;
    INSERT INTO food106_checks VALUES (test_id,detail);
END;
$$;

-- Oracle: AVG вычисляется прямо по заказам, кандидаты — независимым RANK.
CREATE TEMP VIEW food106_expected AS
WITH money AS (
    SELECT restaurant_id, sum(total_amount) total, avg(total_amount) average
    FROM "order" WHERE status='доставлен' GROUP BY restaurant_id
), dishes AS (
    SELECT o.restaurant_id,p.product_name,
           rank() OVER (PARTITION BY o.restaurant_id ORDER BY sum(s.quantity) DESC) AS place
    FROM "order" o JOIN order_structure s USING (order_id) JOIN product p USING (product_id)
    WHERE o.status='доставлен' GROUP BY o.restaurant_id,p.product_id
), users AS (
    SELECT o.restaurant_id,c.login,
           rank() OVER (PARTITION BY o.restaurant_id ORDER BY count(*) DESC) AS place
    FROM "order" o JOIN client c USING (client_id)
    WHERE o.status='доставлен' GROUP BY o.restaurant_id,c.client_id
)
SELECT r.restaurant_id,r.restaurant_name,coalesce(m.total,0) total_amount,coalesce(m.average,0) avg_amount,
       ARRAY(SELECT product_name FROM dishes WHERE restaurant_id=r.restaurant_id AND place=1) allowed_products,
       ARRAY(SELECT login FROM users WHERE restaurant_id=r.restaurant_id AND place=1) allowed_users
FROM restaurant r LEFT JOIN money m USING (restaurant_id);

CREATE TEMP TABLE food106_actual AS SELECT * FROM get_statistic() WITH NO DATA;

CREATE FUNCTION pg_temp.compare(test_id text, baseline boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    expected_count integer;
    valid_money boolean;
    valid_choices boolean;
    largest_group bigint;
BEGIN
    DELETE FROM food106_actual;
    IF baseline THEN
        EXECUTE 'INSERT INTO food106_actual SELECT * FROM pg_temp.get_statistic_baseline()';
    ELSE
        INSERT INTO food106_actual SELECT * FROM get_statistic();
    END IF;
    SELECT count(*) INTO expected_count FROM food106_expected;
    SELECT NOT EXISTS (
        (SELECT restaurant_name,total_amount,avg_amount FROM food106_actual
         EXCEPT ALL SELECT restaurant_name,total_amount,avg_amount FROM food106_expected)
        UNION ALL
        (SELECT restaurant_name,total_amount,avg_amount FROM food106_expected
         EXCEPT ALL SELECT restaurant_name,total_amount,avg_amount FROM food106_actual)
    ) INTO valid_money;

    SELECT coalesce(max(n),0) INTO largest_group FROM (
        SELECT count(*) AS n FROM food106_actual GROUP BY restaurant_name,total_amount,avg_amount
    ) groups;
    IF largest_group > 6 THEN
        RAISE EXCEPTION 'Предел точного сопоставления теста: % одинаковых денежных строк', largest_group;
    END IF;
    -- Точное сопоставление ограничено группами до шести строк, а не размером партии.
    -- Для повторяющихся строк проверяется отдельное назначение каждого ресторана.
    WITH RECURSIVE actual AS (
        SELECT a.*,row_number() OVER (PARTITION BY restaurant_name,total_amount,avg_amount) AS slot
        FROM food106_actual a
    ), sizes AS (
        SELECT restaurant_name,total_amount,avg_amount,count(*) AS slots FROM actual GROUP BY 1,2,3
    ), pairs AS (
        SELECT a.restaurant_name,a.total_amount,a.avg_amount,a.slot,e.restaurant_id
        FROM actual a JOIN food106_expected e USING (restaurant_name,total_amount,avg_amount)
        WHERE (a.best_product_name=ANY(e.allowed_products)
               OR (cardinality(e.allowed_products)=0 AND a.best_product_name IS NULL))
          AND (a.best_user=ANY(e.allowed_users)
               OR (cardinality(e.allowed_users)=0 AND a.best_user IS NULL))
    ), matches (restaurant_name,total_amount,avg_amount,slot,used) AS (
        SELECT restaurant_name,total_amount,avg_amount,0::bigint,ARRAY[]::uuid[] FROM sizes
        UNION ALL
        SELECT m.restaurant_name,m.total_amount,m.avg_amount,p.slot,m.used||p.restaurant_id
        FROM matches m JOIN pairs p USING (restaurant_name,total_amount,avg_amount)
        WHERE p.slot=m.slot+1 AND NOT p.restaurant_id=ANY(m.used)
    )
    SELECT NOT EXISTS (
        SELECT 1 FROM sizes s WHERE NOT EXISTS (
            SELECT 1 FROM matches m WHERE (m.restaurant_name,m.total_amount,m.avg_amount,m.slot)=
                (s.restaurant_name,s.total_amount,s.avg_amount,s.slots))
    ) INTO valid_choices;
    PERFORM pg_temp.ok(test_id,valid_money AND valid_choices,format(
        'строк=%s, максимальная группа одинаковых денежных строк=%s, суммы и лидеры совпали',
        expected_count,largest_group));
END;
$$;

\if :{?generated}
    SELECT pg_temp.compare('G01-new');
    SELECT pg_temp.compare('G02-old',true);
    \if :{?lifecycle}
        CALL erase_test_data();
        SELECT pg_temp.ok('G03',NOT EXISTS (SELECT 1 FROM get_statistic()),
            'после erase_test_data() статистика пуста');
        CALL insert_test_data(10);
        SET CONSTRAINTS ALL IMMEDIATE;
        SET CONSTRAINTS ALL DEFERRED;
        SELECT pg_temp.compare('G04-reseed-new');
        SELECT pg_temp.compare('G05-reseed-old',true);
    \endif
\else
    -- Ожидания зафиксированы заранее. Единичный заказ 1,25 × 800,11
    -- даёт 1 000,14 + 100,01. Первая «Двойня» 1 375+1 100+5 225,
    -- вторая 2 750. Ничья 2 200+2 200+1 100+1 100+1 100.
    SELECT pg_temp.ok('T01',NOT EXISTS (SELECT 1 FROM get_statistic()),'пустая схема: 0 строк');
    SELECT pg_temp.ok('T02',p.proargnames=ARRAY['restaurant_name','best_product_name','total_amount','avg_amount','best_user']
        AND p.proallargtypes=ARRAY['varchar'::regtype::oid,'varchar'::regtype::oid,'numeric'::regtype::oid,
                                  'numeric'::regtype::oid,'varchar'::regtype::oid]
        AND p.proretset AND p.provolatile='v','компоновка, имена, типы, SETOF, VOLATILE')
    FROM pg_proc p WHERE p.oid='storozhev_food.get_statistic()'::regprocedure;

    CREATE FUNCTION pg_temp.id(n integer) RETURNS uuid LANGUAGE sql IMMUTABLE
    RETURN lpad(n::text,32,'0')::uuid;
    INSERT INTO address (address_id,street,house_number)
    SELECT pg_temp.id(n),'Контрольная',n::text FROM unnest(ARRAY[1,11,12,13,14,15,16,17]) n;
    INSERT INTO restaurant (restaurant_id,restaurant_name,address_id,description,work_start,work_end,
                            inn,ogrn,settlement_account,status)
    VALUES (pg_temp.id(11),'Пусто',pg_temp.id(11),'Проверка','08:00','22:00',
            '7700000011','1027700000011','40702810000000000011','активен');
    SELECT pg_temp.ok('T03',
      (SELECT count(*)=1 AND bool_and(restaurant_name='Пусто' AND total_amount=0 AND avg_amount=0
       AND best_product_name IS NULL AND best_user IS NULL) FROM get_statistic()),
       'один ресторан без заказов: одна строка, 0/0 и NULL/NULL');

    INSERT INTO restaurant (restaurant_id,restaurant_name,address_id,description,work_start,work_end,
                            inn,ogrn,settlement_account,status)
    SELECT pg_temp.id(n),name,pg_temp.id(n),'Проверка','08:00','22:00',
           '77000000'||n,'10277000000'||n,'407028100000000000'||n,'активен'
    FROM (VALUES (12,'Ожидание'),(13,'Один'),(14,'Двойня'),(15,'Двойня'),(16,'Ничья'),(17,'Блюда-тёзки')) f(n,name);
    INSERT INTO client (client_id,login,password,phone_number)
    SELECT pg_temp.id(n),login,md5(login),'700'||n
    FROM (VALUES (1,'Частый клиент'),(2,'Дорогой клиент'),(3,'Лидер 1'),(4,'Лидер 2'),(5,'Третий'),(6,'Другой')) f(n,login);
    INSERT INTO client_address SELECT pg_temp.id(n),pg_temp.id(1) FROM generate_series(1,6) n;
    INSERT INTO courier (courier_id,last_name,first_name,phone_number,status,hire_date)
    VALUES (pg_temp.id(9),'Контрольный','Курьер','7000','свободен','2026-12-01');
    INSERT INTO product_category VALUES (pg_temp.id(10),'Проверочная');
    INSERT INTO product (product_id,product_name,price,restaurant_id,product_category_id,status,description)
    SELECT pg_temp.id(n),name,price,pg_temp.id(r),pg_temp.id(10),'доступно','Проверка'
    FROM (VALUES (20,'Ожидает',1000,12),(21,'С копейками',800.11,13),
        (22,'Чаще встречается',500,14),(23,'Больше единиц',500,14),
        (24,'Добавка 1',500,14),(25,'Добавка 2',500,14),(26,'Добавка 3',500,14),
        (27,'Другое блюдо',1000,15),(28,'Лидер-блюдо 1',500,16),(29,'Лидер-блюдо 2',500,16),
        (30,'Блюдо ниже максимума',1000,16),(31,'Одинаковое блюдо',1000,17),
        (32,'Одинаковое блюдо',1000,17),(33,'Выигравшее блюдо',1000,17)) f(n,name,price,r);

    INSERT INTO "order" (order_id,restaurant_id,client_id,address_id,courier_id,order_timestamp,
                         delivery_timestamp,order_amount,status,description)
    SELECT pg_temp.id(n),pg_temp.id(r),pg_temp.id(c),pg_temp.id(1),
           CASE WHEN state IN ('доставлен','в_доставке') THEN pg_temp.id(9) END,
           '2026-12-02 10:00',CASE WHEN state='доставлен' THEN timestamp '2026-12-02 11:00' END,
           amount,state::order_status,'Проверка'
    FROM (VALUES (34,12,1,'создан',1000),(35,12,1,'готовится',1000),(36,12,1,'в_доставке',1000),
        (37,12,1,'отменён',1000),(38,13,6,'доставлен',1000.14),
        (40,14,1,'доставлен',1250),(41,14,1,'доставлен',1000),(42,14,2,'доставлен',4750),
        (43,14,2,'отменён',50000),(44,15,6,'доставлен',2500),
        (50,16,3,'доставлен',2000),(51,16,4,'доставлен',2000),
        (52,16,3,'доставлен',1000),(53,16,4,'доставлен',1000),(54,16,5,'доставлен',1000),
        (55,17,5,'доставлен',2000),(56,17,5,'доставлен',2000),(57,17,5,'доставлен',3000))
        f(n,r,c,state,amount);
    INSERT INTO order_structure (order_id,product_id,quantity)
    SELECT pg_temp.id(n),pg_temp.id(p),qty
    FROM (VALUES (34,20,1),(35,20,1),(36,20,1),(37,20,1),(38,21,1.25),
        (40,22,2),(40,24,0.5),(41,22,2),(42,23,8),(42,24,0.5),(42,25,0.5),(42,26,0.5),
        (43,22,100),(44,27,2.5),(50,28,4),(51,29,4),(52,30,1),(53,30,1),(54,30,1),
        (55,31,2),(56,32,2),(57,33,3)) f(n,p,qty);
    SET CONSTRAINTS ALL IMMEDIATE;

    -- Полный снимок физических таблиц для проверки отсутствия побочных эффектов.
    CREATE FUNCTION pg_temp.data_digest() RETURNS jsonb LANGUAGE plpgsql AS $$
    DECLARE storage record; content jsonb; result jsonb := '{}'::jsonb;
    BEGIN
        FOR storage IN SELECT tablename FROM pg_catalog.pg_tables WHERE schemaname='storozhev_food' LOOP
            EXECUTE format('SELECT jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)) FROM storozhev_food.%I t',
                           storage.tablename) INTO content;
            result := result || jsonb_build_object(storage.tablename,content);
        END LOOP;
        RETURN result;
    END;
    $$;
    SELECT pg_temp.data_digest() AS data_before \gset
    SELECT pg_temp.compare('T04-new');
    SELECT pg_temp.ok('T05',count(*)=7 AND bool_and(total_amount>=avg_amount)
       AND bool_and(total_amount=0 OR (best_user IS NOT NULL AND best_product_name IS NOT NULL)),
       'E.5: семь ресторанов, деньги и лидеры согласованы') FROM food106_actual;
    SELECT pg_temp.ok('T06',EXISTS (SELECT 1 FROM food106_actual WHERE restaurant_name='Ожидание'
        AND total_amount=0 AND avg_amount=0 AND best_product_name IS NULL AND best_user IS NULL),
        'четыре недоставленных заказа не учитываются');
    SELECT pg_temp.ok('T07',EXISTS (SELECT 1 FROM food106_actual WHERE restaurant_name='Один'
        AND total_amount=1100.15 AND avg_amount=1100.15 AND best_product_name='С копейками' AND best_user='Другой'),
        '1,25 единицы: база 1000,14 + комиссия 100,01, итог 1100,15');
    SELECT pg_temp.ok('T08',EXISTS (SELECT 1 FROM food106_actual WHERE restaurant_name='Двойня'
        AND total_amount=7700 AND avg_amount=7700.00::numeric/3),'1375 + 1100 + 5225 = 7700, среднее 7700/3');
    SELECT pg_temp.ok('T09',EXISTS (SELECT 1 FROM food106_actual WHERE total_amount=7700 AND restaurant_name='Двойня'
        AND best_product_name='Больше единиц'),'8 единиц в одном заказе выигрывают у 4 единиц в двух');
    SELECT pg_temp.ok('T10',EXISTS (SELECT 1 FROM food106_actual WHERE total_amount=7700 AND restaurant_name='Двойня'
        AND best_user='Частый клиент'),'два заказа выигрывают у одного с большей суммой и большим числом позиций');
    SELECT pg_temp.ok('T11',(SELECT count(*) FROM food106_actual WHERE restaurant_name='Двойня')=2
        AND EXISTS (SELECT 1 FROM food106_actual WHERE restaurant_name='Двойня' AND total_amount=2750
                    AND avg_amount=2750 AND best_product_name='Другое блюдо' AND best_user='Другой'),
        'две одноимённые строки, 7700 и 2750, разные лидеры');
    SELECT pg_temp.ok('T12',EXISTS (SELECT 1 FROM food106_actual WHERE restaurant_name='Блюда-тёзки'
        AND best_product_name='Выигравшее блюдо'),'3 единицы выигрывают у двух разных ID с qty 2 и одинаковым именем');

    CREATE TEMP TABLE food106_draws AS SELECT * FROM food106_actual WITH NO DATA;
    SELECT setseed(0.106);
    DO $$
    BEGIN
        FOR draw IN 1..120 LOOP
            INSERT INTO food106_draws SELECT * FROM get_statistic() WHERE restaurant_name='Ничья';
        END LOOP;
    END;
    $$;
    SELECT pg_temp.ok('T13',count(*)=120 AND bool_and(total_amount=7700 AND avg_amount=1540
        AND best_product_name IN ('Лидер-блюдо 1','Лидер-блюдо 2') AND best_user IN ('Лидер 1','Лидер 2')),
        '120 выборов только из лидеров, деньги постоянны') FROM food106_draws;
    SELECT 'DRAWS',best_product_name,best_user,count(*) FROM food106_draws GROUP BY 2,3 ORDER BY 2,3;

    SELECT pg_temp.compare('T14-old',true);
    SELECT pg_temp.ok('T15',pg_temp.data_digest()=:'data_before'::jsonb,'все таблицы совпали со снимком до вызовов');
\endif
SELECT 'FOOD106',id,'PASS',detail FROM food106_checks ORDER BY id;
SELECT 'FOOD106','PASS',count(*) FROM food106_checks;
ROLLBACK;
