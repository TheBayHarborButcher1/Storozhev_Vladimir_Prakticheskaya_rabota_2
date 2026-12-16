\set ON_ERROR_STOP on
\encoding UTF8
\pset format unaligned
\pset fieldsep '|'
SET search_path TO storozhev_food, pg_catalog;
BEGIN;

-- E.1/E.2 и BR-5: успешная вставка, точные значения, UUID по умолчанию.
-- N: точный SQLSTATE и доступная диагностика, состояние product не меняется.
CREATE TEMP TABLE food104_results (id text PRIMARY KEY, result text);
CREATE FUNCTION pg_temp.ok(test_id text, matches boolean, actual text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    IF matches IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAIL %: %', test_id, actual; END IF;
    INSERT INTO food104_results VALUES (test_id,actual);
END;
$$;

INSERT INTO address (address_id,street,house_number) VALUES ('00000000-0000-0000-0000-000000000001','Тестовая','4');
INSERT INTO restaurant (restaurant_id,restaurant_name,address_id,description,work_start,work_end,
                        inn,ogrn,settlement_account,status)
VALUES ('00000000-0000-0000-0000-000000000002','Кухня E.1','00000000-0000-0000-0000-000000000001',
        'Фикстура','08:00','22:00','0123456789','1027700000001','01234567890123456789','активен');
INSERT INTO product_category VALUES ('00000000-0000-0000-0000-000000000003','Категория E.1');

SELECT count(*) AS before FROM product \gset
CALL add_product(p_restaurant_id => '00000000-0000-0000-0000-000000000002',
    p_product_category_id => '00000000-0000-0000-0000-000000000003',
    p_name => 'Тестовое блюдо', p_price => 250, p_rating => 4.5,
    p_status => 'доступно', p_description => 'Описание');
SELECT pg_temp.ok('E.1', (SELECT count(*) FROM product) = :before + 1 AND EXISTS (
    SELECT 1 FROM product WHERE product_name='Тестовое блюдо'
      AND price=250 AND rating=4.5 AND status='доступно' AND description='Описание' AND photo_url IS NULL
      AND restaurant_id='00000000-0000-0000-0000-000000000002'
      AND product_category_id='00000000-0000-0000-0000-000000000003'),
    'прирост 1, все атрибуты совпали, фото по умолчанию NULL');

CALL add_product('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003',
    'Нулевая цена',0,0,'нет_в_наличии','Акция',NULL);
SELECT pg_temp.ok('P02', (SELECT count(*) FROM product)=:before+2 AND EXISTS (
    SELECT 1 FROM product WHERE product_name='Нулевая цена' AND price=0 AND rating=0
      AND status='нет_в_наличии' AND description='Акция' AND photo_url IS NULL),
    'цена и рейтинг 0, фото NULL, прирост 1');

CALL add_product('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000003',
    'Копейки',123.45,NULL,'архив','Фикстура','https://foodexpress.example/e1.jpg');
SELECT pg_temp.ok('P03', (SELECT count(*) FROM product)=:before+3 AND EXISTS (
    SELECT 1 FROM product WHERE product_name='Копейки' AND price=123.45 AND rating IS NULL
      AND status='архив' AND description='Фикстура' AND photo_url='https://foodexpress.example/e1.jpg'),
    'копейки, NULL рейтинга, URL, прирост 1');
SELECT pg_temp.ok('P04', count(*)=3 AND count(DISTINCT product_id)=3 AND bool_and(substr(product_id::text,15,1)='4'),
    'последовательные вызовы выдали три разных UUID v4') FROM product;

CREATE FUNCTION pg_temp.reject(test_id text, delta jsonb, expected_state text,
                               expected_constraint text DEFAULT '', expected_column text DEFAULT '') RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    input jsonb := '{"restaurant":"00000000-0000-0000-0000-000000000002",
        "category":"00000000-0000-0000-0000-000000000003","name":"Отказ","price":"100",
        "rating":"4","status":"доступно","description":"Фикстура","photo":null}'::jsonb || delta;
    prior jsonb;
    later jsonb;
    got_state text;
    got_constraint text;
    got_column text;
BEGIN
    SELECT jsonb_agg(to_jsonb(p) ORDER BY product_id) INTO prior FROM product p;
    BEGIN
        CALL add_product((input->>'restaurant')::uuid,(input->>'category')::uuid,(input->>'name')::varchar,
            (input->>'price')::numeric,(input->>'rating')::numeric,(input->>'status')::product_status,
            input->>'description',input->>'photo');
        RAISE SQLSTATE 'P1040';
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS got_state=RETURNED_SQLSTATE, got_constraint=CONSTRAINT_NAME, got_column=COLUMN_NAME;
    END;
    SELECT jsonb_agg(to_jsonb(p) ORDER BY product_id) INTO later FROM product p;
    PERFORM pg_temp.ok(test_id, (got_state,got_constraint,got_column) =
        (expected_state,expected_constraint,expected_column) AND later IS NOT DISTINCT FROM prior,
        concat_ws(' ',got_state,nullif(got_constraint,''),nullif(got_column,''), 'строки сохранены'));
END;
$$;
SELECT pg_temp.reject('E.2','{"restaurant":"00000000-0000-0000-0000-000000000000"}','23503','product_restaurant_fk');
SELECT pg_temp.reject('N02','{"category":"00000000-0000-0000-0000-000000000000"}','23503','product_category_fk');
SELECT pg_temp.reject('N03','{"restaurant":null}','23502','','restaurant_id');
SELECT pg_temp.reject('N04','{"category":null}','23502','','product_category_id');
SELECT pg_temp.reject('N05','{"name":null}','23502','','product_name');
SELECT pg_temp.reject('N06','{"price":null}','23502','','price');
SELECT pg_temp.reject('N07','{"status":null}','23502','','status');
SELECT pg_temp.reject('N08','{"description":null}','23502','','description');
SELECT pg_temp.reject('N09','{"price":"-0.01"}','23514','product_price_range');
SELECT pg_temp.reject('N10','{"price":"10000.00"}','22003');
SELECT pg_temp.reject('N11','{"price":"8000000"}','22003');
SELECT pg_temp.reject('N12','{"price":"NaN"}','23514','product_price_range');
SELECT pg_temp.reject('N13','{"price":"Infinity"}','22003');
SELECT pg_temp.reject('N14','{"price":"-Infinity"}','22003');
SELECT pg_temp.reject('N15','{"rating":"5.01"}','23514','product_rating_range');
SELECT pg_temp.reject('N16','{"rating":"NaN"}','23514','product_rating_range');
SELECT pg_temp.reject('N17','{"name":""}','23514','product_name_present');
SELECT pg_temp.reject('N18','{"description":""}','23514','product_description_present');
SELECT pg_temp.reject('N19',jsonb_build_object('name',repeat('x',121)),'22001');
SELECT pg_temp.reject('N20','{"status":"снят"}','22P02');
SELECT pg_temp.reject('N21','{"photo":" "}','23514','product_photo_present');

SELECT pg_temp.ok('S01', l.lanname='sql' AND trim(p.prosrc) ~* '^\s*INSERT INTO product'
    AND p.prosrc !~* '\m(SELECT|IF|CASE|RAISE|EXCEPTION)\M',
    'тело SQL-процедуры состоит из INSERT без дублирования проверок')
FROM pg_proc p JOIN pg_language l ON l.oid=p.prolang
WHERE p.pronamespace='storozhev_food'::regnamespace AND p.proname='add_product' AND p.prokind='p';
SELECT 'FOOD104',id,'PASS',result FROM food104_results ORDER BY id;
SELECT 'FOOD104','PASS',count(*) FROM food104_results HAVING count(*)=26;
DO $$ BEGIN IF (SELECT count(*) FROM food104_results)<>26 THEN RAISE EXCEPTION 'Неполный FOOD-104'; END IF; END $$;
ROLLBACK;
