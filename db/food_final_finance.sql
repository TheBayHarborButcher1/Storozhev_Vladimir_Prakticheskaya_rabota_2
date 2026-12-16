\set ON_ERROR_STOP on
\encoding UTF8
\pset format unaligned
\pset fieldsep '|'
SET search_path TO storozhev_food, pg_catalog;
BEGIN;
CREATE FUNCTION pg_temp.id(n integer) RETURNS uuid LANGUAGE sql IMMUTABLE RETURN lpad(n::text,32,'0')::uuid;
CREATE FUNCTION pg_temp.ok(tag text, actual boolean, detail text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
 IF actual IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %: %',tag,detail; END IF;
 RAISE NOTICE '%|PASS|%',tag,detail;
END $$;

CALL erase_test_data();
SELECT pg_temp.ok('F00',NOT EXISTS(SELECT 1 FROM how_much_money),'пустой источник даёт 0 месяцев');
SELECT pg_temp.ok('F01',array_agg(column_name::text ORDER BY ordinal_position)=
 ARRAY['year_month','sum_no_commission','sum_with_commission','commission','prev_commission','commission_diff','courier_pay','net_profit']
 AND array_agg(data_type::text ORDER BY ordinal_position)=ARRAY['text','numeric','numeric','numeric','numeric','numeric','numeric','numeric']
 AND pg_get_viewdef('how_much_money'::regclass) ILIKE '%WITH RECURSIVE%',
 'порядок, типы 8 полей и рекурсивный CTE')
FROM information_schema.columns WHERE table_schema='storozhev_food' AND table_name='how_much_money';

INSERT INTO client VALUES(pg_temp.id(1),'final-finance',md5('fixture'),'9000001');
INSERT INTO address(address_id,street,house_number) VALUES(pg_temp.id(2),'Финансы','1'),(pg_temp.id(3),'Финансы','2');
INSERT INTO client_address VALUES(pg_temp.id(1),pg_temp.id(2));
INSERT INTO restaurant(restaurant_id,restaurant_name,address_id,description,work_start,work_end,inn,ogrn,settlement_account,status)
VALUES(pg_temp.id(4),'Финансы',pg_temp.id(3),'Фикстура','08:00','22:00','7712345678','1027712345678','40702810000000000000','активен');
INSERT INTO product_category VALUES(pg_temp.id(5),'Финансы');
INSERT INTO product(product_id,product_name,product_category_id,price,restaurant_id,status,description)
VALUES(pg_temp.id(6),'Копейки',pg_temp.id(5),1000.15,pg_temp.id(4),'доступно','Фикстура'),
      (pg_temp.id(7),'Корзина из пяти единиц',pg_temp.id(5),1000,pg_temp.id(4),'доступно','Фикстура');
INSERT INTO courier(courier_id,last_name,first_name,phone_number,status,hire_date,coefficient)
VALUES(pg_temp.id(8),'Тестов','Иван','9000002','свободен','2024-01-01',0.3),
      (pg_temp.id(9),'Тестов','Олег','9000003','свободен','2024-01-01',0.1);

SAVEPOINT ordinary_fixture;

-- 2024-12 на границе года, 2025-01 без доставок и одна доставка в феврале.
INSERT INTO "order"(order_id,courier_id,client_id,address_id,restaurant_id,order_timestamp,delivery_timestamp,order_amount,status,description)
SELECT pg_temp.id(id),pg_temp.id(8),pg_temp.id(1),pg_temp.id(2),pg_temp.id(4),placed,delivered,base,state::order_status,'Фикстура'
FROM (VALUES (11,timestamp '2024-12-31 23:58',timestamp '2025-01-01 00:01',1000.15,'доставлен'),
             (12,timestamp '2025-01-17',NULL,1000.15,'отменён'),
             (13,timestamp '2025-02-01',timestamp '2025-02-01 01:00',2000.30,'доставлен')) v(id,placed,delivered,base,state);
INSERT INTO order_structure(order_id,product_id,quantity)
SELECT pg_temp.id(id),pg_temp.id(6),qty FROM (VALUES (11,1),(12,1),(13,2)) v(id,qty);
INSERT INTO courier_pay VALUES (2024,12,pg_temp.id(8),30.01,0.3),(2025,2,pg_temp.id(8),20,0.1);
SET CONSTRAINTS ALL IMMEDIATE;
WITH e(label,base,total,fee,prev,diff,pay,profit) AS (VALUES
 ('2024-12',1000.15,1100.17,100.02,NULL::numeric,NULL::numeric,30.01,70.01),
 ('2025-01',0,0,0,100.02,-100.02,0,0),
 ('2025-02',2000.30,2200.33,200.03,0,200.03,20,180.03))
SELECT pg_temp.ok('F02',NOT EXISTS ((SELECT * FROM e EXCEPT ALL SELECT * FROM how_much_money)
 UNION ALL (SELECT * FROM how_much_money EXCEPT ALL SELECT * FROM e)),
 'ручные 3 строки: переход года, нулевой месяц, prev/diff и прибыль, группировка по оформлению');

SET CONSTRAINTS ALL DEFERRED;
CREATE FUNCTION pg_temp.add_order(n integer, rider integer, dish integer, qty numeric, placed timestamp,
                                  delivered timestamp, state order_status) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
 INSERT INTO "order"(order_id,courier_id,client_id,address_id,restaurant_id,order_timestamp,delivery_timestamp,order_amount,status,description)
 SELECT pg_temp.id(n),pg_temp.id(rider),pg_temp.id(1),pg_temp.id(2),pg_temp.id(4),placed,delivered,
        round(price*qty,2),state,'Финансовая фикстура' FROM product WHERE product_id=pg_temp.id(dish);
 INSERT INTO order_structure(order_id,product_id,quantity) VALUES(pg_temp.id(n),pg_temp.id(dish),qty);
END $$;
SELECT pg_temp.add_order(21,8,6,1,date_trunc('month',localtimestamp)-interval '1 minute',
  date_trunc('month',localtimestamp)+interval '1 minute','доставлен');
SELECT pg_temp.add_order(22,8,6,1,localtimestamp,localtimestamp,'доставлен');
SELECT pg_temp.add_order(23,8,6,20,localtimestamp,NULL,'отменён');
SET CONSTRAINTS ALL IMMEDIATE;
CALL courier_salary();
SELECT pg_temp.ok('S01',amount=30.01 AND coefficient_used=0.3 AND
 (SELECT coefficient=0.1 FROM courier WHERE courier_id=pg_temp.id(8)),
 '30,01 ₽ при ставке 0,3; заказ предыдущего месяца и отмена исключены')
FROM courier_pay WHERE courier_id=pg_temp.id(8) AND (year,month)=(extract(year FROM localtimestamp),extract(month FROM localtimestamp));
SET CONSTRAINTS ALL DEFERRED;
SELECT pg_temp.add_order(24,8,6,1,localtimestamp,localtimestamp,'доставлен');
SET CONSTRAINTS ALL IMMEDIATE;
CALL courier_salary();
CALL courier_salary();
SELECT pg_temp.ok('S02',count(*)=1 AND bool_and(amount=60.01 AND coefficient_used=0.3),
 'прибавлена доставка, 0,3 × 200,04 = 60,01; повтор без дубликата')
FROM courier_pay WHERE courier_id=pg_temp.id(8) AND (year,month)=(extract(year FROM localtimestamp),extract(month FROM localtimestamp));


-- Technical capacity scenario from the teacher, isolated from the ordinary fixture.
-- The former CHECK rejected valid computed amounts above 500000 (SQLSTATE 23514).
ROLLBACK TO SAVEPOINT ordinary_fixture;
DELETE FROM courier WHERE courier_id = pg_temp.id(8);
UPDATE courier SET coefficient = 0.5 WHERE courier_id = pg_temp.id(9);
INSERT INTO "order"(order_id,courier_id,client_id,address_id,restaurant_id,
                    order_timestamp,delivery_timestamp,order_amount,status,description)
SELECT pg_temp.id(10000+g),pg_temp.id(9),pg_temp.id(1),pg_temp.id(2),pg_temp.id(4),
       localtimestamp,localtimestamp,5000,'доставлен','Технический сценарий преподавателя'
FROM generate_series(1,3000) g;
INSERT INTO order_structure(order_id,product_id,quantity)
SELECT pg_temp.id(10000+g),pg_temp.id(7),5 FROM generate_series(1,3000) g;
SET CONSTRAINTS ALL IMMEDIATE;
SELECT pg_temp.ok('T01',count(*)=3000 AND min(order_amount)=5000 AND max(order_amount)=5000
  AND min(commission)=500 AND max(commission)=500 AND sum(commission)=1500000
  AND sum(total_amount)=16500000 AND sum(quantity*unit_price)=15000000,
  format('доставки=%s; позиции=%s; комиссии=%s; итог=%s',
         count(*),sum(quantity*unit_price),sum(commission),sum(total_amount)))
FROM "order" JOIN order_structure USING(order_id);
CALL courier_salary();
SELECT pg_temp.ok('T02',count(*)=1 AND min(amount)=750000 AND min(coefficient_used)=0.5
  AND (SELECT coefficient=0.5 FROM courier WHERE courier_id=pg_temp.id(9)),
  format('строк=%s; сумма=%s; ставка=%s; следующая=%s',
         count(*),min(amount),min(coefficient_used),(SELECT coefficient FROM courier WHERE courier_id=pg_temp.id(9))))
FROM courier_pay WHERE (year,month)=(extract(year FROM localtimestamp),extract(month FROM localtimestamp));
-- Simulate a different prospective rate: the existing month keeps its own rate.
UPDATE courier SET coefficient=0.2 WHERE courier_id=pg_temp.id(9);
CALL courier_salary();
SELECT pg_temp.ok('T03',count(*)=1 AND min(amount)=750000 AND min(coefficient_used)=0.5
  AND (SELECT coefficient=0.5 FROM courier WHERE courier_id=pg_temp.id(9)),
  format('после повтора строк=%s; сумма=%s; ставка=%s; следующая=%s',
         count(*),min(amount),min(coefficient_used),(SELECT coefficient FROM courier WHERE courier_id=pg_temp.id(9))))
FROM courier_pay;
SELECT pg_temp.ok('T04',count(*)=1 AND bool_and(year_month=to_char(localtimestamp,'YYYY-MM')
  AND sum_no_commission=15000000 AND sum_with_commission=16500000 AND commission=1500000
  AND courier_pay=750000 AND net_profit=750000),
  coalesce(jsonb_agg(to_jsonb(m))::text,'пусто')) FROM how_much_money m;
SELECT pg_temp.ok('T05',count(*)=1 AND bool_and(total_amount=16500000 AND avg_amount=5500
  AND best_product_name='Корзина из пяти единиц' AND best_user='final-finance'),
  coalesce(jsonb_agg(to_jsonb(s))::text,'пусто')) FROM get_statistic() s;

-- Separate storage probes. Direct updates are rolled back with the fixture.
CREATE FUNCTION pg_temp.reject_money(tag text, statement text, state text, constraint_id text DEFAULT '')
RETURNS void LANGUAGE plpgsql AS $$
DECLARE found_state text; found_constraint text;
BEGIN
 BEGIN
   EXECUTE statement;
 EXCEPTION WHEN OTHERS THEN
   GET STACKED DIAGNOSTICS found_state=RETURNED_SQLSTATE, found_constraint=CONSTRAINT_NAME;
 END;
 PERFORM pg_temp.ok(tag,(found_state,found_constraint)=(state,constraint_id),
   concat_ws(' ',coalesce(found_state,'accepted'),found_constraint));
END $$;
WITH p AS (UPDATE courier_pay SET amount=999999.99 RETURNING amount)
SELECT pg_temp.ok('T06',count(*)=1 AND min(amount)=999999.99,min(amount)::text) FROM p;
SELECT pg_temp.reject_money('T07',$q$UPDATE courier_pay SET amount=1000000$q$,'22003');
SELECT pg_temp.reject_money('T08',$q$UPDATE courier_pay SET amount='Infinity'$q$,'22003');
SELECT pg_temp.reject_money('T09',$q$UPDATE courier_pay SET amount='-Infinity'$q$,'22003');
SELECT pg_temp.reject_money('T10',$q$UPDATE "order" SET order_amount=100000 WHERE order_id=pg_temp.id(10001)$q$,'22003');
SELECT pg_temp.reject_money('T11',$q$UPDATE "order" SET order_amount='NaN' WHERE order_id=pg_temp.id(10001)$q$,
  '23514','order_amount_range');
SELECT pg_temp.reject_money('T12',$q$UPDATE "order" SET order_amount=909.08 WHERE order_id=pg_temp.id(10001)$q$,
  '23514','order_total_minimum');
-- A new order captures the maximum menu price; subsequent menu changes preserve it.
SET CONSTRAINTS ALL DEFERRED;
UPDATE product SET price=9999.99 WHERE product_id=pg_temp.id(7);
INSERT INTO "order"(order_id,client_id,address_id,restaurant_id,order_timestamp,order_amount,status,description)
VALUES (pg_temp.id(14001),pg_temp.id(1),pg_temp.id(2),pg_temp.id(4),localtimestamp,9999.99,'создан','Technical price snapshot');
INSERT INTO order_structure(order_id,product_id,quantity) VALUES(pg_temp.id(14001),pg_temp.id(7),1);
UPDATE product SET price=9500 WHERE product_id=pg_temp.id(7);
SET CONSTRAINTS ALL IMMEDIATE;
SELECT pg_temp.ok('T13',count(*)=1 AND bool_and(price=9500 AND unit_price=9999.99
  AND order_amount=9999.99 AND commission=1000 AND total_amount=10999.99),
  format('menu=%s; snapshot=%s; base=%s; fee=%s; total=%s',
         min(price),min(unit_price),min(order_amount),min(commission),min(total_amount)))
FROM "order" JOIN order_structure USING(order_id) JOIN product USING(product_id)
WHERE order_id=pg_temp.id(14001);
ROLLBACK;
