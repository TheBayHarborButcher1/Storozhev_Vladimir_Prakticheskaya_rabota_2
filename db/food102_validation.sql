\set ON_ERROR_STOP on
\encoding UTF8
\pset format unaligned
\pset fieldsep '|'
SET search_path TO storozhev_food, pg_catalog;

-- Матрица ожиданий, заданная до запусков.
-- C.1–C.4/C.9: 0 после очистки; точный прирост n/5n/6n; 4n адресов клиентов;
-- каждая итерация C.9 добавляет свою партию, старые строки остаются равны снимку.
-- C.5–C.7: нет пустых или недопустимых NULL; UUID v4, MD5, активный курьер.
-- C.8: шесть месячных начислений, сумма из доставок, тариф из независимой шкалы.
-- D.1–D.13: ноль нарушений связей, стоимости, комиссий, дат, оплат и ключей.
-- D.14: среднее всех отзывов, включая NULL при отсутствии, для блюд и ресторанов.
-- EXT: связность, распределения, даты занятости, снимки цен, допустимые сценарии
-- оплат и отзывов; разнообразие проверяется там, где его позволяет размер партии.
-- NEG: 22023 для NULL/0/-1; поздняя ошибка оставляет все таблицы без изменений.
-- COMPAT: FOOD-103 очищает все 12 таблиц; FOOD-107 и FOOD-108 согласованы по месяцам.

CREATE TEMP VIEW food102_counts AS
SELECT 'client' AS name, count(*) AS rows FROM client
UNION ALL SELECT 'courier', count(*) FROM courier
UNION ALL SELECT 'product_category', count(*) FROM product_category
UNION ALL SELECT 'restaurant', count(*) FROM restaurant
UNION ALL SELECT 'address', count(*) FROM address
UNION ALL SELECT 'product', count(*) FROM product
UNION ALL SELECT 'order', count(*) FROM "order"
UNION ALL SELECT 'review', count(*) FROM review
UNION ALL SELECT 'payment', count(*) FROM payment
UNION ALL SELECT 'client_address', count(*) FROM client_address
UNION ALL SELECT 'order_structure', count(*) FROM order_structure
UNION ALL SELECT 'courier_pay', count(*) FROM courier_pay;

CREATE FUNCTION pg_temp.require(ok boolean, message text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF ok IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'FOOD-102 FAIL: %', message;
    END IF;
END;
$$;

CREATE FUNCTION pg_temp.inventory() RETURNS jsonb LANGUAGE sql AS $$
    SELECT jsonb_object_agg(name, rows) FROM food102_counts;
$$;

CREATE FUNCTION pg_temp.check_delta(before_rows jsonb, n integer, label text) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    delta jsonb;
BEGIN
    SELECT jsonb_object_agg(name, rows - (before_rows ->> name)::bigint) INTO delta FROM food102_counts;
    PERFORM pg_temp.require(
        (delta->>'client')::bigint = n AND (delta->>'courier')::bigint = n
        AND (delta->>'product_category')::bigint = n AND (delta->>'restaurant')::bigint = n
        AND (delta->>'address')::bigint = 5*n AND (delta->>'product')::bigint = 5*n
        AND (delta->>'order')::bigint = 5*n AND (delta->>'review')::bigint = 5*n
        AND (delta->>'courier_pay')::bigint = 6*n AND (delta->>'client_address')::bigint >= 4*n
        AND (delta->>'order_structure')::bigint >= 5*n AND (delta->>'payment')::bigint > 0,
        label || ' C.3 неправильный прирост: ' || delta);
    RAISE NOTICE 'DELTA|%|%', label, delta;
END;
$$;

CREATE TEMP TABLE food102_before (table_name text, row_value jsonb);

CREATE FUNCTION pg_temp.snapshot() RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    table_label text;
BEGIN
    DELETE FROM food102_before;
    FOR table_label IN SELECT name FROM food102_counts LOOP
        EXECUTE format('INSERT INTO food102_before SELECT %L, to_jsonb(t) FROM storozhev_food.%I t',
                       table_label, table_label);
    END LOOP;
END;
$$;

CREATE FUNCTION pg_temp.check_preserved() RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    table_label text;
    different boolean;
BEGIN
    FOR table_label IN SELECT name FROM food102_counts LOOP
        EXECUTE format('SELECT EXISTS (SELECT row_value FROM food102_before WHERE table_name = %L
                        EXCEPT ALL SELECT to_jsonb(t) FROM storozhev_food.%I t)', table_label, table_label)
        INTO different;
        PERFORM pg_temp.require(NOT different, 'C.9 изменены старые строки ' || table_label);
    END LOOP;
END;
$$;

-- Шкала проверяющей стороны. Диапазоны включают все границы BR-10.2.
CREATE TEMP TABLE food102_tariff (delivery_count int8range, coefficient numeric);
INSERT INTO food102_tariff VALUES
    ('[0,151)',0.1), ('[151,251)',0.2), ('[251,501)',0.3), ('[501,)',0.5);

CREATE FUNCTION pg_temp.check_dataset(n integer, label text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    bad boolean;
    column_info record;
    measured jsonb;
BEGIN
    -- C.4, D.6/D.10, правила адресов.
    PERFORM pg_temp.require(
        (SELECT count(*) FROM restaurant) = n
        AND (SELECT count(DISTINCT address_id) FROM client_address) = 4*n
        AND (SELECT count(DISTINCT address_id) FROM "order") = 4*n
        AND NOT EXISTS (SELECT 1 FROM restaurant r JOIN client_address ca USING (address_id))
        AND NOT EXISTS (SELECT 1 FROM address a WHERE NOT EXISTS (
            SELECT 1 FROM restaurant r WHERE r.address_id = a.address_id) AND NOT EXISTS (
            SELECT 1 FROM client_address ca WHERE ca.address_id = a.address_id))
        AND NOT EXISTS (SELECT 1 FROM client c WHERE NOT EXISTS (SELECT 1 FROM client_address ca WHERE ca.client_id = c.client_id))
        AND NOT EXISTS (SELECT 1 FROM "order" o LEFT JOIN client_address ca USING (client_id,address_id) WHERE ca.client_id IS NULL)
        AND NOT EXISTS (SELECT 1 FROM client_address GROUP BY client_id,address_id HAVING count(*) > 1),
        'C.4 / D.6 / D.10 адреса');

    -- C.5/C.6 для всех полей, с уточнением о nullable courier_id.
    FOR column_info IN
        SELECT table_name, column_name, data_type, is_nullable, character_maximum_length
        FROM information_schema.columns WHERE table_schema = 'storozhev_food'
          AND table_name IN (SELECT name FROM food102_counts)
    LOOP
        IF column_info.is_nullable = 'NO' THEN
            EXECUTE format('SELECT EXISTS(SELECT 1 FROM storozhev_food.%I WHERE %I IS NULL)',
                           column_info.table_name,column_info.column_name) INTO bad;
            PERFORM pg_temp.require(NOT bad, 'C.6 NULL в ' || column_info.table_name || '.' || column_info.column_name);
        END IF;
        IF column_info.data_type IN ('text','character varying') THEN
            EXECUTE format('SELECT EXISTS(SELECT 1 FROM storozhev_food.%I WHERE %I !~ %L OR length(%I) > %s)',
                           column_info.table_name, column_info.column_name, '[^[:space:]]',
                           column_info.column_name, coalesce(column_info.character_maximum_length,2147483647)) INTO bad;
            PERFORM pg_temp.require(NOT bad, 'C.5 пустой или чрезмерно длинный текст');
        ELSIF column_info.data_type = 'uuid' THEN
            EXECUTE format('SELECT EXISTS(SELECT 1 FROM storozhev_food.%I WHERE substr(%I::text,15,1) <> ''4'')',
                           column_info.table_name,column_info.column_name) INTO bad;
            PERFORM pg_temp.require(NOT bad, 'BR-11.1 UUID не версии 4');
        END IF;
    END LOOP;
    PERFORM pg_temp.require(NOT EXISTS (SELECT 1 FROM client WHERE password !~ '^[0-9a-f]{32}$')
        AND EXISTS (SELECT 1 FROM courier WHERE status <> 'уволен'), 'BR-2.3 / C.7 MD5 и активный курьер');

    -- D.1: каждая из 17 декларативных связей, результат anti-join по реальным данным.
    FOR column_info IN
        SELECT conrelid::regclass AS source, confrelid::regclass AS target,
               c.conname, string_agg(format('s.%1$I = t.%2$I', sa.attname, ta.attname), ' AND ') AS predicate,
               string_agg(format('s.%I IS NOT NULL', sa.attname), ' AND ') AS present
        FROM pg_constraint c
        CROSS JOIN LATERAL unnest(c.conkey,c.confkey) AS k(src,dst)
        JOIN pg_attribute sa ON sa.attrelid=c.conrelid AND sa.attnum=k.src
        JOIN pg_attribute ta ON ta.attrelid=c.confrelid AND ta.attnum=k.dst
        WHERE c.contype='f' AND c.connamespace='storozhev_food'::regnamespace
        GROUP BY c.conrelid,c.confrelid,c.conname
    LOOP
        EXECUTE format('SELECT EXISTS(SELECT 1 FROM %s s WHERE %s AND NOT EXISTS (SELECT 1 FROM %s t WHERE %s))',
                       column_info.source,column_info.present,column_info.target,column_info.predicate) INTO bad;
        PERFORM pg_temp.require(NOT bad, 'D.1 ' || column_info.conname);
    END LOOP;

    -- D.2–D.5 / D.7 / D.11: независимый пересчёт по всему составу.
    PERFORM pg_temp.require(NOT EXISTS (
        SELECT 1 FROM "order" o LEFT JOIN LATERAL (
            SELECT count(*) AS size, count(DISTINCT os.product_id) AS different,
                   bool_and(p.restaurant_id=o.restaurant_id AND os.quantity>0 AND os.unit_price=p.price) AS valid,
                   round(sum(os.quantity*os.unit_price),2) AS subtotal
            FROM order_structure os JOIN product p USING (product_id) WHERE os.order_id=o.order_id
        ) b ON true WHERE b.size NOT BETWEEN 1 AND 5 OR b.size<>b.different OR b.valid IS NOT TRUE
            OR b.subtotal IS DISTINCT FROM o.order_amount OR o.total_amount<1000
            OR o.commission<>round(o.order_amount/10,2) OR o.total_amount<>o.order_amount+o.commission
            OR o.delivery_timestamp<o.order_timestamp
    ), 'D.2–D.5, D.7, D.11 позиции и арифметика');

    PERFORM pg_temp.require(NOT EXISTS (
        SELECT 1 FROM "order" o LEFT JOIN courier c USING (courier_id)
        WHERE o.order_timestamp < greatest(date_trunc('month',localtimestamp)-interval '5 months',
                                            localtimestamp-interval '180 days'-interval '15 minutes')
           OR o.order_timestamp > localtimestamp OR o.delivery_timestamp > localtimestamp
           OR (o.status='доставлен') <> (o.delivery_timestamp IS NOT NULL)
           OR (o.status IN ('доставлен','в_доставке') AND o.courier_id IS NULL)
           OR o.order_timestamp::date<c.hire_date OR o.order_timestamp::date>c.dismissal_date
           OR o.delivery_timestamp::date>c.dismissal_date
           OR (o.status='в_доставке' AND c.status<>'на_доставке')
           OR (o.status='готовится' AND o.courier_id IS NOT NULL AND c.status<>'занят')
           OR (o.status IN ('создан','готовится','в_доставке')
               AND (o.restaurant_id IN (SELECT restaurant_id FROM restaurant WHERE status='неактивен')
               OR EXISTS (SELECT 1 FROM order_structure os JOIN product p USING (product_id)
                          WHERE os.order_id=o.order_id AND p.status<>'доступно')))
    ) AND NOT EXISTS (SELECT 1 FROM "order" WHERE status='в_доставке' GROUP BY courier_id HAVING count(*)>1)
      AND NOT EXISTS (SELECT 1 FROM courier c WHERE c.status='на_доставке' AND NOT EXISTS (
          SELECT 1 FROM "order" o WHERE o.courier_id=c.courier_id AND o.status='в_доставке'))
      AND NOT EXISTS (SELECT 1 FROM restaurant WHERE work_end<=work_start)
      AND NOT EXISTS (SELECT 1 FROM courier WHERE hire_date < current_date-180 OR hire_date>current_date
                      OR dismissal_date<hire_date OR dismissal_date>current_date
                      OR (status='уволен')<>(dismissal_date IS NOT NULL)),
      'D.5 / D.12 / D.13 даты, график и трудоустройство');

    -- D.8–D.9 и поправка от 09.12.2026: нет квоты на попытки.
    PERFORM pg_temp.require(NOT EXISTS (
        SELECT 1 FROM "order" o CROSS JOIN LATERAL (
            SELECT count(*) AS attempts, count(*) FILTER (WHERE p.status='успех') AS successes,
                   count(*) FILTER (WHERE p.status='ошибка') AS failures,
                   count(*) FILTER (WHERE p.amount<>o.total_amount OR p.transaction_timestamp<o.order_timestamp
                        OR p.transaction_timestamp>least(o.delivery_timestamp,localtimestamp)) AS invalid
            FROM payment p WHERE p.order_id=o.order_id
        ) a WHERE a.invalid>0 OR a.successes>1 OR o.pay_status::text IS DISTINCT FROM
            CASE WHEN a.successes=1 THEN 'оплачен'
                 WHEN a.attempts>0 AND a.failures=a.attempts THEN 'ошибка' ELSE 'ожидает' END
    ), 'D.8–D.9 сумма, дата, число успехов и статус');
    PERFORM pg_temp.require(
        (SELECT count(DISTINCT login)=count(*) AND count(DISTINCT phone_number)=count(*) FROM client)
        AND (SELECT count(DISTINCT inn)=count(*) AND count(DISTINCT ogrn)=count(*) FROM restaurant)
        AND (SELECT count(DISTINCT transaction_reference)=count(*) FROM payment)
        AND NOT EXISTS (SELECT 1 FROM address GROUP BY street,house_number,apartment_office HAVING count(*)>1),
        'BR-2.2 / BR-8.3 / FOOD-101 уникальность');

    -- BR-9 и D.14: проверяются все отзывы, блюда и рестораны.
    PERFORM pg_temp.require(NOT EXISTS (
        SELECT 1 FROM review r JOIN "order" o USING (order_id)
        WHERE r.client_id<>o.client_id OR r.rating NOT BETWEEN 1 AND 5 OR o.delivery_timestamp IS NULL
           OR r.review_timestamp<o.delivery_timestamp OR r.review_timestamp>localtimestamp
           OR (r.entity_type='заказ' AND r.entity_id<>r.order_id)
           OR (r.entity_type='ресторан' AND r.entity_id<>o.restaurant_id)
           OR (r.entity_type='блюдо' AND NOT EXISTS (
               SELECT 1 FROM order_structure s WHERE s.order_id=r.order_id AND s.product_id=r.entity_id))
    ) AND NOT EXISTS (SELECT 1 FROM review GROUP BY order_id,entity_type,entity_id HAVING count(*)>1)
      AND NOT EXISTS (
        SELECT 1 FROM product p LEFT JOIN (
            SELECT entity_id, round(avg(rating),2) AS average FROM review WHERE entity_type='блюдо' GROUP BY entity_id
        ) r ON r.entity_id=p.product_id WHERE p.rating IS DISTINCT FROM r.average
    ) AND NOT EXISTS (
        SELECT 1 FROM restaurant p LEFT JOIN (
            SELECT entity_id, round(avg(rating),2) AS average FROM review WHERE entity_type='ресторан' GROUP BY entity_id
        ) r ON r.entity_id=p.restaurant_id WHERE p.rating IS DISTINCT FROM r.average
    ), 'BR-9 / D.14 цель и среднее всех оценок');

    -- C.8: oracle по диапазонам и комиссии как разности фактических итогов.
    PERFORM pg_temp.require(NOT EXISTS (
        WITH months AS (
            SELECT (date_trunc('month', current_date) - make_interval(months => offset_month))::date AS period
            FROM generate_series(0,5) AS offset_month
        ), actual_deliveries AS (
            SELECT courier_id, date_trunc('month',order_timestamp)::date AS period,
                   count(*) AS deliveries, sum(total_amount-order_amount) AS earned
            FROM "order" WHERE status='доставлен' GROUP BY 1,2
        ), expected AS (
            SELECT c.courier_id, m.period, tariff.coefficient,
                   round(tariff.coefficient*coalesce(now_month.earned,0),2) AS amount
            FROM courier c CROSS JOIN months m
            LEFT JOIN actual_deliveries now_month ON now_month.courier_id=c.courier_id AND now_month.period=m.period
            LEFT JOIN actual_deliveries prior ON prior.courier_id=c.courier_id AND prior.period =
                (least(m.period,date_trunc('month',c.dismissal_date::timestamp)::date)-interval '1 month')::date
            JOIN food102_tariff tariff ON tariff.delivery_count @> coalesce(prior.deliveries,0)
        ), actual AS (
            SELECT courier_id, make_date(year,month,1) AS period, coefficient_used AS coefficient, amount FROM courier_pay
        )
        SELECT * FROM expected FULL JOIN actual USING (courier_id,period)
        WHERE expected.amount IS DISTINCT FROM actual.amount
           OR expected.coefficient IS DISTINCT FROM actual.coefficient
    ) AND NOT EXISTS (
        SELECT 1 FROM courier c CROSS JOIN LATERAL (
            SELECT count(*) AS deliveries FROM "order" o
            WHERE o.status='доставлен' AND o.courier_id=c.courier_id AND date_trunc('month',o.order_timestamp) =
                CASE WHEN c.dismissal_date IS NULL THEN date_trunc('month',localtimestamp)
                     ELSE date_trunc('month',c.dismissal_date::timestamp)-interval '1 month' END
        ) previous JOIN food102_tariff tariff ON tariff.delivery_count @> previous.deliveries
        WHERE c.coefficient IS DISTINCT FROM tariff.coefficient
    ), 'C.8 полный диапазон месяцев, суммы, тарифы и прекращение назначения после увольнения');

    PERFORM pg_temp.require(
        (SELECT count(DISTINCT size)>1 FROM (SELECT count(*) AS size FROM order_structure GROUP BY order_id) a)
        AND (SELECT count(DISTINCT entity_type)=3 FROM review)
        AND EXISTS (SELECT 1 FROM "order" o WHERE NOT EXISTS (SELECT 1 FROM payment p WHERE p.order_id=o.order_id))
        AND EXISTS (SELECT 1 FROM payment WHERE status='в_обработке')
        AND EXISTS (SELECT 1 FROM payment WHERE status='ошибка')
        AND EXISTS (SELECT 1 FROM payment GROUP BY order_id HAVING count(*)>1 AND count(*) FILTER (WHERE status='успех')=1)
        AND EXISTS (SELECT 1 FROM payment GROUP BY order_id HAVING count(*)=1 AND count(*) FILTER (WHERE status='успех')=1),
        'EXT минимум структур, типов отзывов и сценариев оплаты');
    IF n>=2 THEN
        PERFORM pg_temp.require(
            EXISTS (SELECT 1 FROM client_address GROUP BY address_id HAVING count(*)>1)
            AND (SELECT count(DISTINCT cardinality)>1 FROM (SELECT count(*) cardinality FROM client_address GROUP BY client_id) a)
            AND NOT EXISTS (SELECT 1 FROM "order" GROUP BY client_id HAVING count(DISTINCT restaurant_id)<2)
            AND (SELECT count(DISTINCT courier_id)>1 FROM "order" WHERE status='доставлен')
            AND (SELECT count(DISTINCT product_category_name)>1 FROM product_category),
            'EXT разделяемые адреса и связи между пулами');
    END IF;
    IF n>=3 THEN
        PERFORM pg_temp.require(EXISTS (SELECT 1 FROM courier WHERE status='уволен')
            AND (SELECT count(DISTINCT status)=5 FROM "order")
            AND (SELECT count(DISTINCT status)=3 FROM product), 'EXT статусы полной партии');
    END IF;

    SELECT jsonb_build_object(
        'address_counts', (SELECT jsonb_agg(DISTINCT cnt ORDER BY cnt) FROM (SELECT count(*) cnt FROM client_address GROUP BY client_id) a),
        'basket_sizes', (SELECT jsonb_agg(DISTINCT cnt ORDER BY cnt) FROM (SELECT count(*) cnt FROM order_structure GROUP BY order_id) a),
        'shared_addresses', (SELECT count(*) FROM (SELECT address_id FROM client_address GROUP BY address_id HAVING count(*)>1) a),
        'multi_restaurant_clients', (SELECT count(*) FROM (SELECT client_id FROM "order" GROUP BY client_id HAVING count(DISTINCT restaurant_id)>1) a),
        'multi_courier_clients', (SELECT count(*) FROM (SELECT client_id FROM "order" WHERE courier_id IS NOT NULL GROUP BY client_id HAVING count(DISTINCT courier_id)>1) a),
        'cross_category_restaurants', (SELECT count(*) FROM (SELECT restaurant_id FROM product GROUP BY restaurant_id HAVING count(DISTINCT product_category_id)>1) a),
        'categories', (SELECT count(DISTINCT product_category_name) FROM product_category),
        'restaurant_names', (SELECT count(DISTINCT restaurant_name) FROM restaurant),
        'dish_names', (SELECT count(DISTINCT product_name) FROM product),
        'order_status', (SELECT jsonb_object_agg(status,cnt) FROM (SELECT status,count(*) cnt FROM "order" GROUP BY status) a),
        'courier_status', (SELECT jsonb_object_agg(status,cnt) FROM (SELECT status,count(*) cnt FROM courier GROUP BY status) a),
        'restaurant_status', (SELECT jsonb_object_agg(status,cnt) FROM (SELECT status,count(*) cnt FROM restaurant GROUP BY status) a),
        'product_status', (SELECT jsonb_object_agg(status,cnt) FROM (SELECT status,count(*) cnt FROM product GROUP BY status) a),
        'payment_status', (SELECT jsonb_object_agg(status,cnt) FROM (SELECT status,count(*) cnt FROM payment GROUP BY status) a),
        'pay_status', (SELECT jsonb_object_agg(pay_status,cnt) FROM (SELECT pay_status,count(*) cnt FROM "order" GROUP BY pay_status) a),
        'attempt_counts', (SELECT jsonb_object_agg(attempts,cnt) FROM (
            SELECT attempts,count(*) cnt FROM (SELECT count(p.payment_id) attempts FROM "order" LEFT JOIN payment p USING(order_id) GROUP BY order_id) b
            GROUP BY attempts) a),
        'review_types', (SELECT jsonb_object_agg(entity_type,cnt) FROM (SELECT entity_type,count(*) cnt FROM review GROUP BY entity_type) a),
        'rated_products', (SELECT count(rating) FROM product),
        'rated_restaurants', (SELECT count(rating) FROM restaurant),
        'product_photos', (SELECT count(photo_url) FROM product),
        'review_photos', (SELECT count(photo_url) FROM review),
        'dismissed_paid', (SELECT count(DISTINCT c.courier_id) FROM courier c JOIN courier_pay cp USING (courier_id)
                          WHERE (cp.year,cp.month)=(extract(year FROM c.dismissal_date),extract(month FROM c.dismissal_date)) AND cp.amount>0),
        'rates_used', (SELECT jsonb_agg(DISTINCT coefficient_used ORDER BY coefficient_used) FROM courier_pay),
        'peak_deliveries', (SELECT max(cnt) FROM (SELECT count(*) cnt FROM "order" WHERE status='доставлен'
                               GROUP BY courier_id,date_trunc('month',order_timestamp)) a)
    ) INTO measured;
    RAISE NOTICE 'DISTRIBUTION|%|%', label, measured;
    RAISE NOTICE 'PASS|%|C.4–C.8, D.1–D.14 и дополнительные инварианты', label;
END;
$$;

\if :{?load_n}
    SELECT pg_temp.require(NOT EXISTS (SELECT 1 FROM food102_counts WHERE rows<>0), 'чистая нагрузочная база');
    SELECT pg_temp.inventory() AS load_before \gset
    \timing on
    CALL insert_test_data(:load_n);
    \timing off
    SELECT pg_temp.check_delta(:'load_before'::jsonb,:load_n,'load-' || :load_n);
    SELECT pg_temp.check_dataset(:load_n,'load-' || :load_n);
\else
    CALL erase_test_data();
    SELECT pg_temp.require(NOT EXISTS (SELECT 1 FROM food102_counts WHERE rows<>0), 'C.1 пустая схема');
    SELECT pg_temp.inventory() AS empty_before \gset
    SELECT setseed(0.102);
    CALL insert_test_data(1);
    SELECT pg_temp.check_delta(:'empty_before'::jsonb,1,'minimal');
    SELECT pg_temp.check_dataset(1,'minimal');

    CALL erase_test_data();
    SELECT pg_temp.require(NOT EXISTS (SELECT 1 FROM food102_counts WHERE rows<>0), 'FOOD-103 очистка непустой базы');
    SELECT setseed(-0.684);
    CALL insert_test_data(10);
    SELECT pg_temp.check_delta(:'empty_before'::jsonb,10,'first-10');
    SELECT pg_temp.check_dataset(10,'first-10');
    SELECT pg_temp.snapshot();

    -- C.9: один DO, одна транзакция, отдельная проверка каждого прироста.
    SELECT pg_temp.inventory() AS repeat_before \gset
    \timing on
    DO $$
    DECLARE
        previous jsonb;
    BEGIN
        FOR iteration IN 1..10 LOOP
            previous := pg_temp.inventory();
            PERFORM pg_temp.snapshot();
            CALL insert_test_data(10);
            PERFORM pg_temp.check_delta(previous, 10, 'C.9-' || iteration);
            PERFORM pg_temp.check_preserved();
        END LOOP;
    END;
    $$;
    \timing off
    SELECT pg_temp.check_delta(:'repeat_before'::jsonb,100,'C.9-total');
    SELECT pg_temp.check_preserved();
    SELECT pg_temp.check_dataset(110,'after-C.9');

    -- Проверка повторного запуска FOOD-107 по последнему сгенерированному месяцу.
    BEGIN;
    SELECT pg_temp.inventory() AS salary_before \gset
    SELECT pg_temp.snapshot();
    CALL courier_salary();
    CALL courier_salary();
    SELECT pg_temp.check_preserved();
    SELECT pg_temp.require(pg_temp.inventory()=:'salary_before'::jsonb,'FOOD-107 повторный расчёт не добавляет строки');
    ROLLBACK;

    -- FOOD-108: независимая месячная сетка и все денежные колонки.
    SELECT pg_temp.require(NOT EXISTS (
        WITH months AS (
            SELECT to_char(m,'YYYY-MM') AS label
            FROM (SELECT min(date_trunc('month',order_timestamp)) AS first,
                         max(date_trunc('month',order_timestamp)) AS last FROM "order" WHERE status='доставлен') b
            CROSS JOIN LATERAL generate_series(b.first,b.last,interval '1 month') m
        ), truth AS (
            SELECT label, coalesce(o.base,0) AS base, coalesce(o.total,0) AS total,
                   coalesce(o.total-o.base,0) AS commission, coalesce(p.wages,0) AS wages
            FROM months
            LEFT JOIN (SELECT to_char(order_timestamp,'YYYY-MM') lbl,sum(order_amount) base,sum(total_amount) total
                       FROM "order" WHERE status='доставлен' GROUP BY 1) o ON o.lbl=label
            LEFT JOIN (SELECT to_char(make_date(year,month,1),'YYYY-MM') lbl,sum(amount) wages
                       FROM courier_pay GROUP BY 1) p ON p.lbl=label
        ), expected AS (
            SELECT label,base,total,commission,lag(commission) OVER (ORDER BY label) AS prev,wages FROM truth
        )
        SELECT * FROM expected e FULL JOIN how_much_money h ON h.year_month=e.label
        WHERE (h.year_month,h.sum_no_commission,h.sum_with_commission,h.commission,h.prev_commission,
               h.commission_diff,h.courier_pay,h.net_profit) IS DISTINCT FROM
              (e.label,e.base,e.total,e.commission,e.prev,e.commission-e.prev,e.wages,e.commission-e.wages)
    ), 'FOOD-108 месяцы и все колонки');

    -- Недопустимые параметры и поздний отказ после генерации заказов/отзывов.
    SELECT pg_temp.snapshot();
    DO $$
    DECLARE
        arg integer;
    BEGIN
        FOREACH arg IN ARRAY ARRAY[NULL::integer,0,-1] LOOP
            BEGIN
                CALL insert_test_data(arg);
                RAISE EXCEPTION 'Ожидался 22023 для %', arg;
            EXCEPTION WHEN invalid_parameter_value THEN
                RAISE NOTICE 'PASS|argument %|22023', arg;
            END;
        END LOOP;
    END;
    $$;
    SELECT pg_temp.check_preserved();
    SELECT pg_temp.inventory() AS negative_before \gset

    \if :{?no_test_ddl}
        \echo 'Отказ после записи отзывов проверяется отдельно владельцем схемы'
    \else
    BEGIN;
    CREATE FUNCTION pg_temp.reject_accrual() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM review r WHERE NOT EXISTS (
            SELECT 1 FROM food102_before b WHERE b.table_name='review' AND b.row_value=to_jsonb(r))
        ) THEN
            RAISE EXCEPTION 'Проверка не дошла до поздней стадии';
        END IF;
        RAISE EXCEPTION 'Контрольная ошибка после отзывов' USING ERRCODE='P1020';
    END;
    $$;
    CREATE TRIGGER food102_injected_failure BEFORE INSERT ON courier_pay
        FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_accrual();
    DO $$
    BEGIN
        BEGIN
            CALL insert_test_data(2);
            RAISE EXCEPTION 'Ожидался контрольный отказ';
        EXCEPTION WHEN SQLSTATE 'P1020' THEN
            RAISE NOTICE 'PASS|atomicity|P1020 после вставки отзывов';
        END;
    END;
    $$;
    SELECT pg_temp.check_preserved();
    SELECT pg_temp.require(pg_temp.inventory()=:'negative_before'::jsonb,'атомарность, сравнение всех таблиц');
    ROLLBACK;
    \endif

    -- Контрольные наборы точного размера для шкалы и процедуры FOOD-107.
    BEGIN;
    CREATE TEMP TABLE food102_boundary (courier_id uuid, deliveries integer, next_rate numeric, dismissed boolean);
    INSERT INTO food102_boundary
    SELECT exts.uuid_generate_v4(), deliveries, next_rate, dismissed
    FROM (VALUES (0,0.1,false),(150,0.1,false),(151,0.2,false),(250,0.2,false),
                 (251,0.3,false),(500,0.3,false),(501,0.5,false),(1,0.3,true)) AS b(deliveries,next_rate,dismissed);
    INSERT INTO courier (courier_id,last_name,first_name,phone_number,status,hire_date,dismissal_date,coefficient)
    SELECT courier_id,'Тестов','Иван','000','свободен',current_date-1,NULL,0.1
    FROM food102_boundary WHERE NOT dismissed;
    INSERT INTO courier (courier_id,last_name,first_name,phone_number,status,hire_date,dismissal_date,coefficient)
    SELECT courier_id,'Тестов','Иван','000','уволен',current_date-1,current_date,0.3
    FROM food102_boundary WHERE dismissed;
    -- Все контрольные заказы имеют заданную цену 1000 и комиссию 100.
    UPDATE product SET price=1000 WHERE product_id=(SELECT min(product_id::text)::uuid FROM product);
    CREATE TEMP TABLE boundary_orders AS
    SELECT exts.uuid_generate_v4() AS order_id, b.courier_id, o.client_id, o.address_id,
           p.restaurant_id,p.product_id,p.price,ceil(909.09/p.price) AS quantity
    FROM food102_boundary b CROSS JOIN LATERAL generate_series(1,b.deliveries)
    CROSS JOIN (SELECT client_id,address_id FROM client_address ORDER BY client_id,address_id LIMIT 1) o
    CROSS JOIN (SELECT restaurant_id,product_id,price FROM product ORDER BY product_id LIMIT 1) p;
    INSERT INTO "order" (order_id,courier_id,client_id,address_id,restaurant_id,order_timestamp,
                         delivery_timestamp,order_amount,status,description)
    SELECT order_id,courier_id,client_id,address_id,restaurant_id,localtimestamp,localtimestamp,
           price*quantity,'доставлен','Граница FOOD-107' FROM boundary_orders;
    INSERT INTO order_structure (order_id,product_id,quantity)
    SELECT order_id,product_id,quantity FROM boundary_orders;
    SET CONSTRAINTS ALL IMMEDIATE;
    CALL courier_salary();
    SELECT pg_temp.require(count(*)=8 AND bool_and(c.coefficient=b.next_rate
        AND cp.coefficient_used=CASE WHEN dismissed THEN 0.3 ELSE 0.1 END
        AND cp.amount=b.deliveries*100*CASE WHEN dismissed THEN 0.3 ELSE 0.1 END),
        'граничные коэффициенты FOOD-107') FROM food102_boundary b
    JOIN courier c USING (courier_id)
    JOIN courier_pay cp USING (courier_id);
    SELECT 'BOUNDARY', b.deliveries, dismissed, cp.coefficient_used, c.coefficient AS next_rate, cp.amount
    FROM food102_boundary b JOIN courier c USING(courier_id) JOIN courier_pay cp USING(courier_id)
    ORDER BY dismissed,b.deliveries;
    ROLLBACK;

    BEGIN;
    CALL erase_test_data();
    CALL erase_test_data();
    SELECT pg_temp.require(NOT EXISTS (SELECT 1 FROM food102_counts WHERE rows<>0), 'двойная очистка FOOD-103');
    CALL insert_test_data(1);
    SELECT pg_temp.check_delta(:'empty_before'::jsonb,1,'after-erase');
    SELECT pg_temp.check_dataset(1,'after-erase');
    ROLLBACK;
\endif
SELECT 'RESULT', 'PASS';
