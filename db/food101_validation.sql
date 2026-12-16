\set ON_ERROR_STOP on
\encoding UTF8
SET search_path TO storozhev_food, public;
CREATE TEMP TABLE food101_results (test text PRIMARY KEY, pass boolean NOT NULL, actual text NOT NULL);

CREATE FUNCTION pg_temp.id(n integer) RETURNS uuid LANGUAGE sql IMMUTABLE
RETURN lpad(n::text, 32, '0')::uuid;

CREATE FUNCTION pg_temp.verify(test_name text, predicate boolean, observation text DEFAULT NULL)
RETURNS void LANGUAGE sql AS $$
    INSERT INTO food101_results VALUES (test_name, predicate IS TRUE,
        coalesce(observation, predicate::text, 'NULL'));
$$;

-- Каждый отрицательный сценарий проверяет SQLSTATE и, где доступно, имя ограничения.
-- Подтранзакция откатывает и успешный DML, если требуемого отказа не произошло.
CREATE FUNCTION pg_temp.reject(test_name text, statement text, expected_state text,
                               expected_constraint text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    actual_state text;
    actual_constraint text;
BEGIN
    BEGIN
        EXECUTE statement;
        SET CONSTRAINTS ALL IMMEDIATE;
        RAISE SQLSTATE 'P0099';
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS actual_state = RETURNED_SQLSTATE,
                                actual_constraint = CONSTRAINT_NAME;
    END;
    PERFORM pg_temp.verify(test_name,
        actual_state = expected_state AND
        (expected_constraint IS NULL OR expected_constraint = actual_constraint),
        actual_state || ' ' || actual_constraint);
END;
$$;

INSERT INTO client (client_id, login, password, phone_number) VALUES
    (pg_temp.id(1), 'owner', md5('fixture-owner'), '1001'),
    (pg_temp.id(2), 'other', md5('fixture-other'), '1002');
INSERT INTO address (address_id, street, house_number) VALUES
    (pg_temp.id(3), 'Тестовая', '1'), (pg_temp.id(4), 'Тестовая', '2'),
    (pg_temp.id(5), 'Тестовая', '3'), (pg_temp.id(6), 'Тестовая', '4');
INSERT INTO client_address VALUES (pg_temp.id(1), pg_temp.id(3)), (pg_temp.id(2), pg_temp.id(4));
INSERT INTO restaurant (
    restaurant_id, restaurant_name, address_id, description, work_start, work_end,
    inn, ogrn, settlement_account, status
) VALUES
    (pg_temp.id(7), 'Первый', pg_temp.id(5), 'Фикстура', '08:00', '22:00',
     '0123456789', '1027700000001', '01234567890123456789', 'активен'),
    (pg_temp.id(8), 'Второй', pg_temp.id(6), 'Фикстура', '08:00', '22:00',
     '0123456790', '1027700000002', '01234567890123456789', 'активен');
INSERT INTO courier (courier_id, last_name, first_name, patronymic, phone_number, status, hire_date)
VALUES (pg_temp.id(9), 'Иванов', 'Иван', NULL, '1003', 'свободен', '2026-01-01');
INSERT INTO product_category VALUES (pg_temp.id(10), 'Фикстура');
INSERT INTO product (product_id, product_name, product_category_id, price, restaurant_id, status, description)
VALUES
    (pg_temp.id(11), 'Первое', pg_temp.id(10), 909.09, pg_temp.id(7), 'доступно', 'Фикстура'),
    (pg_temp.id(12), 'Второе', pg_temp.id(10), 1250, pg_temp.id(7), 'доступно', 'Фикстура'),
    (pg_temp.id(13), 'Третье', pg_temp.id(10), 0, pg_temp.id(8), 'доступно', 'Фикстура');
INSERT INTO courier_pay VALUES (2026, 1, pg_temp.id(9), 0, 0.1),
    (2026, 2, pg_temp.id(9), 500000.01, 0.1), (2026, 3, pg_temp.id(9), 45678.91, 0.1);

SELECT pg_temp.verify('R01', count(*) = 2 AND count(DISTINCT inn) = 2
    AND count(DISTINCT ogrn) = 2 AND count(DISTINCT settlement_account) = 1,
    format('ресторанов=%s, ИНН=%s, ОГРН=%s, счёт=%s',
        count(*), count(DISTINCT inn), count(DISTINCT ogrn), min(settlement_account)))
FROM restaurant WHERE settlement_account = '01234567890123456789' AND inn LIKE '0%';
SELECT pg_temp.reject('R02', $$UPDATE restaurant SET inn = '123'$$, '23514', 'restaurant_inn_format');
SELECT pg_temp.reject('R03', $$UPDATE restaurant SET ogrn = '102770000000X'$$, '23514', 'restaurant_ogrn_format');
SELECT pg_temp.reject('R04', $$UPDATE restaurant SET settlement_account = '123'$$, '23514', 'restaurant_account_format');
SELECT pg_temp.reject('R05', $$UPDATE restaurant SET settlement_account = NULL$$, '23502');
SELECT pg_temp.reject('R06', $$UPDATE restaurant SET inn = '0123456789' WHERE restaurant_id = pg_temp.id(8)$$,
    '23505', 'restaurant_inn_key');
SELECT pg_temp.reject('R07', $$UPDATE restaurant SET ogrn = '1027700000001' WHERE restaurant_id = pg_temp.id(8)$$,
    '23505', 'restaurant_ogrn_key');
SELECT pg_temp.verify('N01', last_name = 'Иванов' AND first_name = 'Иван' AND patronymic IS NULL)
FROM courier WHERE courier_id = pg_temp.id(9);
UPDATE courier SET patronymic = 'Иванович' WHERE courier_id = pg_temp.id(9);
SELECT pg_temp.verify('N02', patronymic = 'Иванович') FROM courier WHERE courier_id = pg_temp.id(9);
SELECT pg_temp.reject('N03', $$UPDATE courier SET patronymic = ' '$$, '23514', 'courier_patronymic_present');
SELECT pg_temp.reject('N04', $$UPDATE courier SET first_name = NULL$$, '23502');
SELECT pg_temp.reject('N05', $$UPDATE courier SET last_name = ' '$$, '23514', 'courier_last_name_present');
-- Synthetic type probe before orders capture menu prices.
UPDATE product SET price = 9999.99 WHERE product_id = pg_temp.id(12);
SELECT pg_temp.verify('M01', array_agg(price ORDER BY price) = ARRAY[0, 909.09, 9999.99],
    array_agg(price ORDER BY price)::text) FROM product;
UPDATE product SET price = 1250 WHERE product_id = pg_temp.id(12);
SELECT pg_temp.verify('M02', array_agg(amount ORDER BY amount) = ARRAY[0, 45678.91, 500000.01],
    array_agg(amount ORDER BY amount)::text) FROM courier_pay;
SELECT pg_temp.reject('M03', $$UPDATE product SET price = 8000000$$, '22003');
SELECT pg_temp.reject('M04', $$UPDATE courier_pay SET amount = 3000000$$, '22003');
SELECT pg_temp.reject('M05', $$UPDATE product SET price = -0.01$$, '23514', 'product_price_range');
SELECT pg_temp.reject('M06', $$UPDATE courier_pay SET amount = -0.01$$, '23514', 'courier_pay_amount_range');
SELECT pg_temp.reject('M07', $$UPDATE product SET price = 10000.00$$, '22003');
SELECT pg_temp.reject('M08', $$UPDATE courier_pay SET amount = 1000000$$, '22003');
SELECT pg_temp.reject('M09', $$UPDATE product SET price = 'NaN'$$, '23514', 'product_price_range');
SELECT pg_temp.reject('M10', $$UPDATE courier_pay SET amount = 'NaN'$$, '23514', 'courier_pay_amount_range');

-- Оформление и позиции фиксируются вместе. Каждый следующий этап имеет свой COMMIT.
BEGIN;
INSERT INTO "order" (order_id, client_id, address_id, restaurant_id, order_timestamp, order_amount, status, description)
VALUES (pg_temp.id(20), pg_temp.id(1), pg_temp.id(3), pg_temp.id(7), '2026-01-04 09:00', 909.09, 'создан', 'Фикстура'),
       (pg_temp.id(21), pg_temp.id(2), pg_temp.id(4), pg_temp.id(7), '2026-01-04 09:00', 1250, 'создан', 'Фикстура');
INSERT INTO order_structure (order_id, product_id, quantity)
VALUES (pg_temp.id(20), pg_temp.id(11), 1), (pg_temp.id(21), pg_temp.id(12), 1);
COMMIT;
SELECT pg_temp.verify('O01', courier_id IS NULL AND delivery_timestamp IS NULL AND status = 'создан'
    AND pay_status = 'ожидает' AND commission = 90.91 AND total_amount = 1000
    AND EXISTS (SELECT 1 FROM order_structure WHERE order_id = o.order_id)
    AND NOT EXISTS (SELECT 1 FROM payment WHERE order_id = o.order_id))
FROM "order" o WHERE order_id = pg_temp.id(20);

SELECT pg_temp.reject('O02', $$UPDATE "order" SET status = 'в_доставке' WHERE order_id = pg_temp.id(20)$$,
    '23514', 'order_delivery_courier_required');
SELECT pg_temp.reject('O03', $$UPDATE "order" SET address_id = pg_temp.id(4) WHERE order_id = pg_temp.id(20)$$,
    '23503', 'order_client_address_fk');
SELECT pg_temp.reject('O04', $$INSERT INTO order_structure (order_id, product_id, quantity)
    VALUES (pg_temp.id(20), pg_temp.id(13), 1)$$,
    '23514', 'order_structure_same_restaurant');
SELECT pg_temp.reject('O05', $$DELETE FROM order_structure WHERE order_id = pg_temp.id(20)$$,
    '23514', 'order_requires_position');
SELECT pg_temp.reject('O06', $$UPDATE "order" SET order_amount = 909.08 WHERE order_id = pg_temp.id(20)$$,
    '23514', 'order_total_minimum');
SELECT pg_temp.reject('P01', $$UPDATE "order" SET pay_status = 'оплачен' WHERE order_id = pg_temp.id(20)$$,
    '23514', 'order_pay_status_matches_payments');
SELECT pg_temp.reject('P02', $$INSERT INTO payment (order_id,payment_type,amount,transaction_reference,transaction_timestamp,status)
    VALUES (pg_temp.id(20),'карта',1000.01,'wrong',localtimestamp,'в_обработке')$$,
    '23514', 'payment_matches_order_total');

BEGIN;
INSERT INTO payment VALUES (pg_temp.id(30), pg_temp.id(20), 'карта', 1000, 'attempt-1',
    '2026-01-04 09:01', 'в_обработке');
COMMIT;
SELECT pg_temp.verify('O07', courier_id IS NULL AND pay_status = 'ожидает' AND
    EXISTS (SELECT 1 FROM payment WHERE payment_id = pg_temp.id(30) AND status = 'в_обработке'))
FROM "order" WHERE order_id = pg_temp.id(20);

BEGIN;
UPDATE payment SET status = 'ошибка' WHERE payment_id = pg_temp.id(30);
UPDATE "order" SET status = 'готовится', pay_status = 'ошибка' WHERE order_id = pg_temp.id(20);
COMMIT;
SELECT pg_temp.verify('O08', status = 'готовится' AND pay_status = 'ошибка' AND courier_id IS NULL)
FROM "order" WHERE order_id = pg_temp.id(20);

BEGIN;
UPDATE "order" SET courier_id = pg_temp.id(9) WHERE order_id = pg_temp.id(20);
COMMIT;
SELECT pg_temp.verify('O09', status = 'готовится' AND courier_id = pg_temp.id(9))
FROM "order" WHERE order_id = pg_temp.id(20);

BEGIN;
UPDATE "order" SET status = 'в_доставке' WHERE order_id = pg_temp.id(20);
COMMIT;
SELECT pg_temp.verify('O10', status = 'в_доставке' AND courier_id = pg_temp.id(9) AND
    delivery_timestamp IS NULL AND pay_status = 'ошибка')
FROM "order" WHERE order_id = pg_temp.id(20);
SELECT pg_temp.reject('O11', $$UPDATE "order" SET status = 'доставлен' WHERE order_id = pg_temp.id(20)$$,
    '23514', 'order_delivery_required');
SELECT pg_temp.reject('O12', $$UPDATE "order" SET status = 'доставлен', delivery_timestamp = '2026-01-04 08:00'
    WHERE order_id = pg_temp.id(20)$$, '23514', 'order_delivery_chronology');

BEGIN;
INSERT INTO payment VALUES (pg_temp.id(31), pg_temp.id(20), 'наличные', 1000, 'attempt-2',
    '2026-01-04 09:45', 'успех');
UPDATE "order" SET status = 'доставлен', pay_status = 'оплачен', delivery_timestamp = '2026-01-04 09:45'
WHERE order_id = pg_temp.id(20);
COMMIT;
SELECT pg_temp.verify('O13', status = 'доставлен' AND courier_id = pg_temp.id(9) AND
    delivery_timestamp = '2026-01-04 09:45' AND pay_status = 'оплачен' AND
    (SELECT count(*) FROM payment WHERE order_id = pg_temp.id(20) AND status = 'успех') = 1)
FROM "order" WHERE order_id = pg_temp.id(20);
SELECT pg_temp.reject('O14', $$UPDATE "order" SET courier_id = NULL WHERE order_id = pg_temp.id(20)$$,
    '23514', 'order_delivery_courier_required');
SELECT pg_temp.reject('P03', $$UPDATE payment SET status = 'успех' WHERE payment_id = pg_temp.id(30)$$,
    '23505', 'payment_one_success_key');
SELECT pg_temp.reject('P04', $$DELETE FROM payment WHERE payment_id = pg_temp.id(31)$$,
    '23514', 'order_pay_status_matches_payments');

-- Разрядность проверяется на позиции, согласованной с максимальной базовой суммой.
BEGIN;
UPDATE order_structure SET quantity = 79.999992 WHERE order_id = pg_temp.id(21);
UPDATE "order" SET order_amount = 99999.99 WHERE order_id = pg_temp.id(21);
INSERT INTO payment VALUES (pg_temp.id(32), pg_temp.id(21), 'карта', 109999.99, 'width',
    '2026-01-04 09:15', 'в_обработке');
SET CONSTRAINTS ALL IMMEDIATE;
SELECT pg_temp.verify('M11', quantity * unit_price = 99999.99
    AND order_amount = 99999.99
    AND commission = 10000.00 AND total_amount = 109999.99
    AND amount = total_amount AND pay_status = 'ожидает',
    format('база=%s, комиссия=%s, итог=%s, попытка=%s', order_amount, commission, total_amount, amount))
FROM "order" JOIN payment USING (order_id) JOIN order_structure USING (order_id)
WHERE order_id = pg_temp.id(21);
-- Возвращаем исходное состояние и сохраняем результат проверки.
SET CONSTRAINTS ALL DEFERRED;
DELETE FROM payment WHERE payment_id = pg_temp.id(32);
UPDATE order_structure SET quantity = 1 WHERE order_id = pg_temp.id(21);
UPDATE "order" SET order_amount = 1250 WHERE order_id = pg_temp.id(21);
COMMIT;

-- Отзывы проверяются на отдельном заказе без попыток оплаты.
BEGIN;
INSERT INTO "order" (order_id, client_id, address_id, restaurant_id, order_timestamp, order_amount, status, description)
VALUES (pg_temp.id(22), pg_temp.id(1), pg_temp.id(3), pg_temp.id(7), '2026-01-04 09:00', 909.09, 'создан', 'Отзывы');
INSERT INTO order_structure (order_id, product_id, quantity) VALUES (pg_temp.id(22), pg_temp.id(11), 1);
COMMIT;

INSERT INTO review (review_id, client_id, review_timestamp, entity_id, entity_type, order_id, description, rating)
VALUES
    (pg_temp.id(40), pg_temp.id(1), '2026-01-04 10:00', pg_temp.id(11), 'блюдо', pg_temp.id(22), 'Фикстура', 5),
    (pg_temp.id(41), pg_temp.id(1), '2026-01-04 10:00', pg_temp.id(7), 'ресторан', pg_temp.id(22), 'Фикстура', 4),
    (pg_temp.id(42), pg_temp.id(1), '2026-01-04 10:00', pg_temp.id(22), 'заказ', pg_temp.id(22), 'Фикстура', 3);
SELECT pg_temp.verify('V01', count(*) = 3 AND count(DISTINCT entity_type) = 3, count(*) || ' отзыва')
FROM review WHERE order_id = pg_temp.id(22);
SELECT pg_temp.reject('V02', $$INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id, description, rating)
    VALUES (pg_temp.id(2), localtimestamp, pg_temp.id(12), 'блюдо', pg_temp.id(22), 'Чужой заказ', 5)$$,
    '23503', 'review_order_client_fk');
SELECT pg_temp.reject('V03', $$INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id, description, rating)
    VALUES (pg_temp.id(1), localtimestamp, pg_temp.id(12), 'блюдо', pg_temp.id(22), 'Блюдо из другого заказа', 5)$$,
    '23514', 'review_target_in_order');
SELECT pg_temp.reject('V04', $$UPDATE review SET entity_id = pg_temp.id(99) WHERE review_id = pg_temp.id(40)$$,
    '23514', 'review_target_in_order');
SELECT pg_temp.reject('V05', $$UPDATE review SET entity_id = pg_temp.id(8) WHERE review_id = pg_temp.id(41)$$,
    '23514', 'review_target_in_order');
SELECT pg_temp.reject('V06', $$UPDATE review SET entity_id = pg_temp.id(21) WHERE review_id = pg_temp.id(42)$$,
    '23514', 'review_order_target');
SELECT pg_temp.reject('V07', $$INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id, description, rating)
    VALUES (pg_temp.id(1), localtimestamp, pg_temp.id(11), 'блюдо', pg_temp.id(22), 'Дубликат', 5)$$,
    '23505', 'review_entity_key');
SELECT pg_temp.reject('V08', $$UPDATE review SET client_id = pg_temp.id(2) WHERE review_id = pg_temp.id(40)$$,
    '23503', 'review_order_client_fk');
SELECT pg_temp.reject('V09', $$UPDATE review SET (order_id, client_id) = (pg_temp.id(21), pg_temp.id(2))
    WHERE review_id = pg_temp.id(40)$$, '23514', 'review_target_in_order');
BEGIN;
INSERT INTO order_structure (order_id, product_id, quantity) VALUES (pg_temp.id(22), pg_temp.id(12), 1);
UPDATE "order" SET order_amount = 2159.09 WHERE order_id = pg_temp.id(22);
COMMIT;
SELECT pg_temp.reject('V10', $change$
    DELETE FROM order_structure WHERE order_id = pg_temp.id(22) AND product_id = pg_temp.id(11);
    UPDATE "order" SET order_amount = 1250 WHERE order_id = pg_temp.id(22)$change$,
    '23514', 'review_target_in_order');
SELECT pg_temp.reject('V11', $$UPDATE order_structure SET product_id = pg_temp.id(11)
    WHERE order_id = pg_temp.id(22) AND product_id = pg_temp.id(12)$$, '23505', 'order_structure_pkey');
SELECT pg_temp.reject('V12', $$UPDATE "order" SET (client_id, address_id) = (pg_temp.id(2), pg_temp.id(4))
    WHERE order_id = pg_temp.id(22)$$, '23503', 'review_order_client_fk');
SELECT pg_temp.reject('V13', $change$
    DELETE FROM order_structure WHERE order_id = pg_temp.id(22);
    DELETE FROM "order" WHERE order_id = pg_temp.id(22)$change$, '23503');

UPDATE review SET entity_id = pg_temp.id(12) WHERE review_id = pg_temp.id(40);
SELECT pg_temp.verify('V14', entity_id = pg_temp.id(12)) FROM review WHERE review_id = pg_temp.id(40);
SELECT pg_temp.reject('V15', $$UPDATE product SET restaurant_id = pg_temp.id(8) WHERE product_id = pg_temp.id(12)$$,
    '23514', 'order_structure_same_restaurant');
SELECT pg_temp.reject('V16', $$DELETE FROM product WHERE product_id = pg_temp.id(12)$$,
    '23503', 'order_structure_product_fk');
SELECT pg_temp.reject('V17', $$DELETE FROM restaurant WHERE restaurant_id = pg_temp.id(7)$$, '23503');
SELECT pg_temp.reject('V18', $$UPDATE review SET entity_type = 'ресторан' WHERE review_id = pg_temp.id(40)$$,
    '23514', 'review_target_in_order');
-- Удаление другого блюда должно пройти. Смена ресторана с согласованными позициями
-- всё равно запрещена, пока ресторанный отзыв ссылается на старый ресторан.
BEGIN;
DELETE FROM order_structure WHERE order_id = pg_temp.id(22) AND product_id = pg_temp.id(11);
UPDATE "order" SET order_amount = 1250 WHERE order_id = pg_temp.id(22);
COMMIT;
SELECT pg_temp.reject('V19', $change$UPDATE order_structure SET product_id = pg_temp.id(11)
    WHERE order_id = pg_temp.id(22) AND product_id = pg_temp.id(12);
    UPDATE "order" SET order_amount = 909.09 WHERE order_id = pg_temp.id(22)$change$,
    '23514', 'review_target_in_order');
SELECT pg_temp.reject('V20', $$UPDATE review SET order_id = pg_temp.id(99) WHERE review_id = pg_temp.id(40)$$,
    '23503');
UPDATE product SET price = 909.09 WHERE product_id = pg_temp.id(13);
SELECT pg_temp.reject('V21', $change$
    DELETE FROM review WHERE review_id = pg_temp.id(40);
    DELETE FROM order_structure WHERE order_id = pg_temp.id(22);
    INSERT INTO order_structure (order_id, product_id, quantity) VALUES (pg_temp.id(22), pg_temp.id(13), 1);
    UPDATE "order" SET restaurant_id = pg_temp.id(8), order_amount = 909.09 WHERE order_id = pg_temp.id(22);
$change$, '23514', 'review_target_in_order');
BEGIN;
DELETE FROM review WHERE review_id = pg_temp.id(40);
DELETE FROM order_structure WHERE order_id = pg_temp.id(22);
INSERT INTO order_structure (order_id, product_id, quantity) VALUES (pg_temp.id(22), pg_temp.id(11), 1);
UPDATE "order" SET order_amount = 909.09 WHERE order_id = pg_temp.id(22);
COMMIT;
SELECT pg_temp.verify('V22', NOT EXISTS (SELECT 1 FROM review WHERE review_id = pg_temp.id(40)) AND
    NOT EXISTS (SELECT 1 FROM order_structure WHERE order_id = pg_temp.id(22) AND product_id = pg_temp.id(12)));
INSERT INTO review (review_id, client_id, review_timestamp, entity_id, entity_type, order_id, description, rating)
VALUES (pg_temp.id(43), pg_temp.id(1), '2026-01-04 10:05', pg_temp.id(11), 'блюдо', pg_temp.id(22), 'Фикстура', 5);

-- BR-7.10 и BR-7.14–7.16. Снимок цены, сумма по позициям, отдельное округление комиссии.
INSERT INTO product (product_id, product_name, product_category_id, price, restaurant_id, status, description)
VALUES
    (pg_temp.id(14), 'Историческая цена', pg_temp.id(10), 500, pg_temp.id(7), 'доступно', 'Фикстура'),
    (pg_temp.id(15), 'Дробная позиция А', pg_temp.id(10), 19.99, pg_temp.id(7), 'доступно', 'Фикстура'),
    (pg_temp.id(16), 'Дробная позиция Б', pg_temp.id(10), 21.99, pg_temp.id(7), 'доступно', 'Фикстура');

BEGIN;
INSERT INTO "order" (order_id, client_id, address_id, restaurant_id, order_timestamp, order_amount, status, description)
VALUES (pg_temp.id(23), pg_temp.id(1), pg_temp.id(3), pg_temp.id(7), '2026-01-05 09:00', 1000, 'создан', 'История');
INSERT INTO order_structure (order_id, product_id, quantity) VALUES (pg_temp.id(23), pg_temp.id(14), 2);
COMMIT;
SELECT pg_temp.verify('H01', unit_price = 500 AND quantity = 2 AND order_amount = 1000
    AND commission = 100 AND total_amount = 1100,
    format('%s × %s; база %s, комиссия %s, итог %s', unit_price, quantity, order_amount, commission, total_amount))
FROM "order" JOIN order_structure USING (order_id) WHERE order_id = pg_temp.id(23);

UPDATE product SET price = 750 WHERE product_id = pg_temp.id(14);
SELECT pg_temp.verify('H02', price = 750 AND unit_price = 500 AND quantity = 2
    AND order_amount = 1000 AND commission = 100 AND total_amount = 1100,
    format('меню %s, снимок %s, база %s, комиссия %s, итог %s', price, unit_price, order_amount, commission, total_amount))
FROM "order" JOIN order_structure USING (order_id) JOIN product USING (product_id) WHERE order_id = pg_temp.id(23);

BEGIN;
INSERT INTO "order" (order_id, client_id, address_id, restaurant_id, order_timestamp, order_amount, status, description)
VALUES (pg_temp.id(24), pg_temp.id(1), pg_temp.id(3), pg_temp.id(7), '2026-01-05 10:00', 1520.99, 'создан', 'Новый заказ');
INSERT INTO order_structure (order_id, product_id, quantity)
VALUES (pg_temp.id(24), pg_temp.id(14), 2), (pg_temp.id(24), pg_temp.id(15), 0.5);
INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
VALUES (pg_temp.id(24), pg_temp.id(16), 0.5, 21.99);
COMMIT;
SELECT pg_temp.verify('H03', count(*) = 3 AND sum(quantity * unit_price) = 1520.99
    AND sum(round(quantity * unit_price, 2)) = 1521.00
    AND max(unit_price) = 750 AND order_amount = 1520.99 AND commission = 152.10 AND total_amount = 1673.09,
    format('позиций %s, сырая сумма %s, сумма округлённых строк %s, комиссия %s, итог %s',
        count(*), sum(quantity * unit_price), sum(round(quantity * unit_price, 2)), commission, total_amount))
FROM "order" JOIN order_structure USING (order_id) WHERE order_id = pg_temp.id(24)
GROUP BY order_amount, commission, total_amount;

SELECT pg_temp.reject('H04', $$UPDATE "order" SET order_amount = 1000.01 WHERE order_id = pg_temp.id(23)$$,
    '23514', 'order_amount_matches_positions');

-- Ни заголовок, ни позиции ошибочного оформления не должны пережить настоящий COMMIT.
BEGIN;
INSERT INTO "order" (order_id, client_id, address_id, restaurant_id, order_timestamp, order_amount, status, description)
VALUES (pg_temp.id(25), pg_temp.id(1), pg_temp.id(3), pg_temp.id(7), '2026-01-05 11:00', 1000, 'создан', 'Несогласованная стоимость');
INSERT INTO order_structure (order_id, product_id, quantity) VALUES (pg_temp.id(25), pg_temp.id(14), 2);
\set ON_ERROR_STOP off
COMMIT;
\set failed_commit_state :SQLSTATE
\set ON_ERROR_STOP on
SELECT pg_temp.verify('H05', :'failed_commit_state' = '23514'
    AND NOT EXISTS (SELECT 1 FROM "order" WHERE order_id = pg_temp.id(25))
    AND NOT EXISTS (SELECT 1 FROM order_structure WHERE order_id = pg_temp.id(25)),
    'COMMIT: ' || :'failed_commit_state' || ', заголовок и позиции отсутствуют: ' ||
    (NOT EXISTS (SELECT 1 FROM "order" WHERE order_id = pg_temp.id(25))
     AND NOT EXISTS (SELECT 1 FROM order_structure WHERE order_id = pg_temp.id(25)))::text);

SELECT pg_temp.reject('H06', $$UPDATE order_structure SET quantity = 3
    WHERE order_id = pg_temp.id(24) AND product_id = pg_temp.id(14)$$,
    '23514', 'order_amount_matches_positions');

BEGIN;
UPDATE order_structure SET quantity = 3 WHERE order_id = pg_temp.id(24) AND product_id = pg_temp.id(14);
UPDATE "order" SET order_amount = 2270.99 WHERE order_id = pg_temp.id(24);
COMMIT;
SELECT pg_temp.verify('H07', status = 'создан' AND quantity = 3 AND unit_price = 750
    AND order_amount = 2270.99 AND commission = 227.10 AND total_amount = 2498.09,
    format('количество %s, база %s, комиссия %s, итог %s', quantity, order_amount, commission, total_amount))
FROM "order" JOIN order_structure USING (order_id)
WHERE order_id = pg_temp.id(24) AND product_id = pg_temp.id(14);

BEGIN;
DELETE FROM order_structure WHERE order_id = pg_temp.id(24) AND product_id = pg_temp.id(16);
UPDATE "order" SET order_amount = 2260 WHERE order_id = pg_temp.id(24);
COMMIT;
SELECT pg_temp.verify('H08', count(*) = 2 AND sum(quantity * unit_price) = 2259.995
    AND order_amount = 2260 AND commission = 226 AND total_amount = 2486,
    format('позиций %s, расчёт до округления %s, база %s, итог %s', count(*), sum(quantity * unit_price), order_amount, total_amount))
FROM "order" JOIN order_structure USING (order_id) WHERE order_id = pg_temp.id(24)
GROUP BY order_amount, commission, total_amount;

BEGIN;
UPDATE order_structure SET product_id = pg_temp.id(16)
WHERE order_id = pg_temp.id(24) AND product_id = pg_temp.id(15);
UPDATE "order" SET order_amount = 2261 WHERE order_id = pg_temp.id(24);
COMMIT;
SELECT pg_temp.verify('H09', quantity = 0.5 AND unit_price = 21.99 AND order_amount = 2261
    AND commission = 226.10 AND total_amount = 2487.10,
    format('новая цена %s, база %s, комиссия %s, итог %s', unit_price, order_amount, commission, total_amount))
FROM "order" JOIN order_structure USING (order_id)
WHERE order_id = pg_temp.id(24) AND product_id = pg_temp.id(16);

SELECT pg_temp.reject('H10', $$UPDATE order_structure SET unit_price = 750 WHERE order_id = pg_temp.id(23)$$,
    '23514', 'order_structure_unit_price_fixed');
SELECT pg_temp.reject('H11', $$INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
    VALUES (pg_temp.id(21), pg_temp.id(14), 1, 500)$$, '23514', 'order_structure_unit_price_matches_menu');
SELECT pg_temp.reject('H12', $$INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
    VALUES (pg_temp.id(21), pg_temp.id(14), 1, -0.01)$$, '23514', 'order_structure_unit_price_matches_menu');
SELECT pg_temp.reject('H13', $$INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
    VALUES (pg_temp.id(21), pg_temp.id(14), 1, 8000000)$$, '22003');
SELECT pg_temp.reject('H14', $$INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
    VALUES (pg_temp.id(21), pg_temp.id(14), 1, 'NaN')$$, '23514', 'order_structure_unit_price_matches_menu');
SELECT pg_temp.reject('H15', $$UPDATE order_structure SET quantity = 0 WHERE order_id = pg_temp.id(24)$$,
    '23514', 'order_structure_quantity_range');
SELECT pg_temp.verify('H16', count(*) = 0, format('несогласованных заказов: %s', count(*)))
FROM "order" o
WHERE o.order_amount IS DISTINCT FROM (
    SELECT round(sum(os.quantity * os.unit_price), 2) FROM order_structure os WHERE os.order_id = o.order_id
);

-- Запросы B.1–B.7 и D.1–D.14 из templates/tests.md с именем учебной схемы.
-- Обёртка сравнивает фактические строки с ожидаемыми значениями.

WITH check_rows AS (
SELECT schema_name FROM information_schema.schemata
WHERE schema_name LIKE '%_food'
)
SELECT pg_temp.verify('B.1', array_agg(schema_name::text ORDER BY schema_name) = ARRAY['storozhev_food'], coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT extname, extnamespace::regnamespace AS schema
FROM pg_extension WHERE extname = 'uuid-ossp'
)
SELECT pg_temp.verify('B.2', count(*) = 1 AND bool_and(extname = 'uuid-ossp' AND schema::text = 'exts'), coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT table_name FROM information_schema.tables
WHERE table_schema = 'storozhev_food' AND table_type = 'BASE TABLE'
ORDER BY table_name
)
SELECT pg_temp.verify('B.3', array_agg(table_name::text ORDER BY table_name) =
     ARRAY['address','client','client_address','courier','courier_pay','order','order_structure','payment','product','product_category','restaurant','review'], coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT table_name, column_name, data_type
FROM information_schema.columns
WHERE table_schema = 'storozhev_food'
  AND column_name LIKE '%_id'
  AND data_type != 'uuid'
)
SELECT pg_temp.verify('B.4', count(*) = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT t.typname, array_agg(e.enumlabel ORDER BY e.enumsortorder) AS values
FROM pg_type t
JOIN pg_enum e ON t.oid = e.enumtypid
JOIN pg_namespace n ON n.oid = t.typnamespace
WHERE n.nspname = 'storozhev_food'
GROUP BY t.typname
ORDER BY t.typname
)
SELECT pg_temp.verify('B.5', count(*) = 8 AND bool_and(check_rows."values"::text = CASE typname
       WHEN 'courier_status' THEN '{свободен,занят,на_доставке,уволен}'
       WHEN 'order_pay_status' THEN '{ожидает,оплачен,ошибка}'
       WHEN 'order_status' THEN '{создан,готовится,в_доставке,доставлен,отменён}'
       WHEN 'payment_status' THEN '{успех,ошибка,в_обработке}'
       WHEN 'payment_type' THEN '{карта,наличные,безнал}'
       WHEN 'product_status' THEN '{доступно,нет_в_наличии,архив}'
       WHEN 'restaurant_status' THEN '{активен,неактивен}'
       WHEN 'review_entity_type' THEN '{блюдо,ресторан,заказ}'
       ELSE '' END), coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT conname, conrelid::regclass AS tbl, confrelid::regclass AS ref
FROM pg_constraint
WHERE contype = 'f'
  AND connamespace = 'storozhev_food'::regnamespace
ORDER BY tbl, conname
)
SELECT pg_temp.verify('B.6', count(*) = 17 AND bool_and(convalidated), coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows JOIN pg_constraint c ON c.conname = check_rows.conname AND c.conrelid = check_rows.tbl;

WITH check_rows AS (
SELECT length(password) AS len, password
FROM client LIMIT 5
)
SELECT pg_temp.verify('B.7', count(*) = 2 AND bool_and(len = 32 AND password ~ '^[0-9a-f]{32}$'), '2 синтетических MD5 при PASS; строки: ' || count(*))
FROM check_rows;

WITH check_rows AS (
SELECT 'order_structure → order' AS fk, count(*) AS orphans
FROM order_structure os
LEFT JOIN "order" o ON os.order_id = o.order_id
WHERE o.order_id IS NULL
UNION ALL
SELECT 'order_structure → product', count(*)
FROM order_structure os
LEFT JOIN product p ON os.product_id = p.product_id
WHERE p.product_id IS NULL
UNION ALL
SELECT 'payment → order', count(*)
FROM payment pmt
LEFT JOIN "order" o ON pmt.order_id = o.order_id
WHERE o.order_id IS NULL
UNION ALL
SELECT 'review → order', count(*)
FROM review r
LEFT JOIN "order" o ON r.order_id = o.order_id
WHERE o.order_id IS NULL
UNION ALL
SELECT 'courier_pay → courier', count(*)
FROM courier_pay cp
LEFT JOIN courier c ON cp.courier_id = c.courier_id
WHERE c.courier_id IS NULL
UNION ALL
SELECT 'client_address → client', count(*)
FROM client_address ca
LEFT JOIN client c ON ca.client_id = c.client_id
WHERE c.client_id IS NULL
UNION ALL
SELECT 'client_address → address', count(*)
FROM client_address ca
LEFT JOIN address a ON ca.address_id = a.address_id
WHERE a.address_id IS NULL
)
SELECT pg_temp.verify('D.1', count(*) = 7 AND bool_and(orphans = 0), coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM "order" WHERE total_amount < 1000
)
SELECT pg_temp.verify('D.2', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM "order" WHERE round(order_amount * 0.10, 2) != commission
)
SELECT pg_temp.verify('D.3', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM "order"
WHERE round(order_amount + commission, 2) != total_amount
)
SELECT pg_temp.verify('D.4', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM "order"
WHERE delivery_timestamp IS NOT NULL AND delivery_timestamp < order_timestamp
)
SELECT pg_temp.verify('D.5', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM "order" o
LEFT JOIN client_address ca
  ON ca.client_id = o.client_id AND ca.address_id = o.address_id
WHERE ca.client_id IS NULL
)
SELECT pg_temp.verify('D.6', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(DISTINCT os.order_id)
FROM order_structure os
JOIN "order" o ON os.order_id = o.order_id
JOIN product p ON os.product_id = p.product_id
WHERE p.restaurant_id != o.restaurant_id
)
SELECT pg_temp.verify('D.7', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT order_id, count(*) AS cnt
FROM payment
WHERE status = 'успех'
GROUP BY order_id
HAVING count(*) != 1
)
SELECT pg_temp.verify('D.8', count(*) = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM payment p
JOIN "order" o ON p.order_id = o.order_id
WHERE p.amount != o.total_amount
)
SELECT pg_temp.verify('D.9', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT client_id, address_id, count(*)
FROM client_address
GROUP BY client_id, address_id
HAVING count(*) > 1
)
SELECT pg_temp.verify('D.10', count(*) = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT order_id, product_id, count(*)
FROM order_structure
GROUP BY order_id, product_id
HAVING count(*) > 1
)
SELECT pg_temp.verify('D.11', count(*) = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM restaurant WHERE work_end <= work_start
)
SELECT pg_temp.verify('D.12', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
SELECT count(*) FROM courier
WHERE dismissal_date IS NOT NULL AND dismissal_date < hire_date
)
SELECT pg_temp.verify('D.13', count(*) = 1 AND min("count") = 0, coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

WITH check_rows AS (
-- product.rating = AVG(review.rating) по отзывам на блюдо
SELECT p.product_id, p.rating,
       (SELECT round(avg(r.rating), 2) FROM review r
        WHERE r.entity_type = 'блюдо' AND r.entity_id = p.product_id) AS expected
FROM product p
WHERE p.rating IS NOT NULL
LIMIT 20
)
SELECT pg_temp.verify('D.14', count(*) = 1 AND bool_and(rating = expected AND rating = 5), coalesce(jsonb_agg(to_jsonb(check_rows))::text, '[]'))
FROM check_rows;

-- Дополнительная проверка авторских и полиморфных ссылок, отсутствующих в D.1.
SELECT pg_temp.verify('V23', count(*) = 0, count(*) || ' недопустимых ссылок')
FROM review r JOIN "order" o USING (order_id)
WHERE r.client_id <> o.client_id
   OR (r.entity_type = 'ресторан' AND r.entity_id <> o.restaurant_id)
   OR (r.entity_type = 'заказ' AND r.entity_id <> o.order_id)
   OR (r.entity_type = 'блюдо' AND NOT EXISTS (
       SELECT 1 FROM order_structure os WHERE os.order_id = r.order_id AND os.product_id = r.entity_id
   ));

SELECT pg_temp.verify('V24', array_agg(column_name::text ORDER BY ordinal_position) =
    ARRAY['review_id','client_id','review_timestamp','entity_id','entity_type','order_id',
          'description','photo_url','rating'])
FROM information_schema.columns WHERE table_schema = 'storozhev_food' AND table_name = 'review';

\pset format unaligned
\pset fieldsep '|'
SELECT * FROM food101_results ORDER BY test;
SELECT count(*) AS executed, count(*) FILTER (WHERE pass) AS passed,
       count(*) FILTER (WHERE NOT pass) AS failed FROM food101_results;
DO $$
BEGIN
    IF (SELECT count(*) FROM food101_results) <> 102 OR EXISTS (SELECT 1 FROM food101_results WHERE NOT pass) THEN
        RAISE EXCEPTION 'Результаты проверки FOOD-101 неполные или есть FAIL';
    END IF;
END;
$$;
