CREATE OR REPLACE PROCEDURE storozhev_food.insert_test_data(value integer)
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
DECLARE
    run_time timestamp := localtimestamp;
    current_month timestamp := date_trunc('month', run_time);
    first_month timestamp := current_month - interval '5 months';
    window_start timestamp := greatest(first_month, run_time - interval '180 days');

    street_names text[] := ARRAY['Садовая','Лесная','Школьная','Набережная','Заречная',
        'Полевая','Молодёжная','Парковая','Солнечная','Луговая','Сиреневая','Гагарина'];
    brand_names text[] := ARRAY['Тёплый хлеб','Кедр','Красный перец','Мята','Соль и рис',
        'Дом у реки','Вишнёвый сад','Северная печь','Оливковая ветвь','Хмели','Каштан','Айва'];
    category_names text[] := ARRAY['Домашнее меню','Обеденное меню','Фирменная подборка','Семейное меню',
        'Сезонное меню','Меню выходного дня','Городская кухня','Дачное меню','Вечернее меню',
        'Любимые блюда','Классическое меню','Меню от шефа'];
    dish_names text[] := ARRAY['Борщ со сметаной','Плов с курицей','Салат с запечённой свёклой',
        'Хачапури с сыром','Яблочный штрудель','Хумус с лепёшкой','Морс из смородины',
        'Судак с овощами','Картофель с грибами','Сырники с ягодами','Паста с томатами','Шашлык из индейки'];
    recipe_notes text[] := ARRAY['с домашним соусом','порция на одного','с сезонными продуктами','по рецепту шефа'];
    first_names text[] := ARRAY['Анна','Иван','Мария','Павел','Дарья','Алексей','Нина','Максим'];
    last_names text[] := ARRAY['Волкова','Крылов','Соколова','Орлов','Лебедева','Кузнецов','Морозова','Смирнов'];
    patronymics text[] := ARRAY['Андреевна','Петрович','Игоревна','Ильич','Олеговна','Сергеевич','Юрьевна','Романович'];

    restaurant_states restaurant_status[] := enum_range(NULL::restaurant_status);
    courier_states courier_status[] := enum_range(NULL::courier_status);
    product_states product_status[] := enum_range(NULL::product_status);
    order_states order_status[] := enum_range(NULL::order_status);
    pay_states order_pay_status[] := enum_range(NULL::order_pay_status);
    payment_states payment_status[] := enum_range(NULL::payment_status);
    payment_types payment_type[] := enum_range(NULL::payment_type);
    review_types review_entity_type[] := enum_range(NULL::review_entity_type);

    client_ids uuid[] := ARRAY[]::uuid[];
    courier_ids uuid[] := ARRAY[]::uuid[];
    category_ids uuid[] := ARRAY[]::uuid[];
    restaurant_ids uuid[] := ARRAY[]::uuid[];
    restaurant_addresses uuid[] := ARRAY[]::uuid[];
    delivery_addresses uuid[] := ARRAY[]::uuid[];
    active_restaurants integer[] := ARRAY[]::integer[];
    active_couriers integer[] := ARRAY[]::integer[];
    busy_couriers integer[] := ARRAY[]::integer[];
    hire_dates date[] := ARRAY[]::date[];
    dismissal_dates date[] := ARRAY[]::date[];
    menu_ids uuid[];
    menu_prices numeric[];
    batch_orders uuid[] := ARRAY[]::uuid[];

    new_id uuid;
    order_key uuid;
    phone text;
    requisites_suffix text;
    street_name text;
    open_hour integer;
    name_index integer;
    recipe_index integer;
    kitchen_offset integer;
    restaurant_state restaurant_status;
    rider_state courier_status;
    hired_on date;
    dismissed_on date;
    restaurant_no integer;
    courier_no integer;
    address_no integer;
    shared_no integer;
    shared_count integer;
    menu_limit integer;
    item_count integer;
    slots integer[];
    pick integer;
    tmp_slot integer;
    item_price numeric;
    unit_prices numeric[];
    quantities numeric[];
    order_value numeric;
    total numeric;
    state order_status;
    pay_state order_pay_status;
    dispatch_month timestamp;
    available_from timestamp;
    available_to timestamp;
    placed timestamp;
    delivered timestamp;
    reviewed_at timestamp;
BEGIN
    IF value IS NULL OR value <= 0 THEN
        RAISE EXCEPTION 'Размер партии должен быть положительным целым числом'
            USING ERRCODE = '22023';
    END IF;
    menu_ids := array_fill(NULL::uuid, ARRAY[value, 5]);
    menu_prices := array_fill(NULL::numeric, ARRAY[value, 5]);

    -- Сначала общие справочники и клиенты партии.
    FOR person IN 1..value LOOP
        INSERT INTO product_category (product_category_name)
        VALUES (category_names[1 + (person - 1) % cardinality(category_names)])
        RETURNING product_category_id INTO new_id;
        category_ids := array_append(category_ids, new_id);

        name_index := 1 + floor(random() * cardinality(first_names))::integer;
        hired_on := window_start::date + floor(random() * 9)::integer;
        dismissed_on := NULL;
        IF person % 5 = 0 OR (person = value AND value >= 3) THEN
            rider_state := courier_states[4];
            dismissed_on := (first_month + interval '3 months')::date + 5 + floor(random() * 16)::integer;
        ELSE
            active_couriers := array_append(active_couriers, person);
            IF cardinality(active_couriers) <= value / 2 THEN
                rider_state := courier_states[3];
            ELSIF (cardinality(active_couriers) - value / 2) % 2 = 0 THEN
                rider_state := courier_states[2];
                busy_couriers := array_append(busy_couriers, person);
            ELSE
                rider_state := courier_states[1];
            END IF;
        END IF;
        INSERT INTO courier (last_name, first_name, patronymic, phone_number, status, hire_date, dismissal_date)
        VALUES (last_names[name_index], first_names[name_index],
                CASE WHEN person % 3 <> 1 THEN patronymics[name_index] END,
                '+79' || lpad(floor(random() * 1000000000)::bigint::text, 9, '0'),
                rider_state, hired_on, dismissed_on)
        RETURNING courier_id INTO new_id;
        courier_ids := array_append(courier_ids, new_id);
        hire_dates := array_append(hire_dates, hired_on);
        dismissal_dates := array_append(dismissal_dates, dismissed_on);

        LOOP
            new_id := exts.uuid_generate_v4();
            phone := '+79' || lpad(floor(random() * 1000000000)::bigint::text, 9, '0');
            INSERT INTO client (client_id, login, password, phone_number)
            VALUES (new_id, 'client_' || new_id, md5(random()::text), phone)
            ON CONFLICT DO NOTHING;
            EXIT WHEN FOUND;
        END LOOP;
        client_ids := array_append(client_ids, new_id);
    END LOOP;

    -- Пулы физических адресов не пересекаются и не переиспользуют адреса прежних партий.
    FOR address_index IN 1..5 * value LOOP
        LOOP
            street_name := street_names[1 + floor(random() * cardinality(street_names))::integer];
            INSERT INTO address (street, house_number, apartment_office)
            VALUES (street_name,
                    (1 + floor(random() * 240)::integer)::text || '/' || (1 + floor(random() * 9)::integer),
                    CASE WHEN address_index > value AND address_index % 5 <> 0
                         THEN (1 + floor(random() * 140)::integer)::text END)
            ON CONFLICT DO NOTHING
            RETURNING address_id INTO new_id;
            EXIT WHEN FOUND;
        END LOOP;
        IF address_index <= value THEN
            restaurant_addresses := array_append(restaurant_addresses, new_id);
        ELSE
            delivery_addresses := array_append(delivery_addresses, new_id);
        END IF;
    END LOOP;

    FOR person IN 1..value LOOP
        INSERT INTO client_address (client_id, address_id)
        SELECT client_ids[person], delivery_addresses[(person - 1) * 4 + slot]
        FROM generate_series(1, 4) AS slot;

        IF value > 1 THEN
            -- Дополнительные адреса соседнего клиента. Его четыре адреса тоже используются.
            shared_count := 1 + (person - 1) % 2;
            shared_no := (person % value) * 4;
            INSERT INTO client_address (client_id, address_id)
            SELECT client_ids[person], delivery_addresses[shared_no + slot]
            FROM generate_series(1, shared_count) AS slot;
        END IF;
    END LOOP;

    FOR kitchen IN 1..value LOOP
        open_hour := 7 + floor(random() * 5)::integer;
        restaurant_state := restaurant_states[1];
        IF kitchen % 3 = 0 THEN
            restaurant_state := restaurant_states[2];
        ELSE
            active_restaurants := array_append(active_restaurants, kitchen);
        END IF;

        LOOP
            requisites_suffix := lpad(floor(random() * 100000000)::integer::text, 8, '0');
            INSERT INTO restaurant (restaurant_name, address_id, description, work_start, work_end,
                                    inn, ogrn, settlement_account, status)
            VALUES (brand_names[1 + (kitchen - 1) % cardinality(brand_names)],
                    restaurant_addresses[kitchen],
                    'Кухня района: ' || category_names[1 + (kitchen - 1) % cardinality(category_names)],
                    make_time(open_hour, 0, 0), make_time(open_hour + 9 + floor(random() * 3)::integer, 0, 0),
                    '77' || requisites_suffix, '10277' || requisites_suffix,
                    '407028100000' || requisites_suffix, restaurant_state)
            ON CONFLICT DO NOTHING
            RETURNING restaurant_id INTO new_id;
            EXIT WHEN FOUND;
        END LOOP;
        restaurant_ids := array_append(restaurant_ids, new_id);

        FOR menu_slot IN 1..5 LOOP
            recipe_index := 1 + ((kitchen - 1) * 5 + menu_slot - 1) % cardinality(dish_names);
            item_price := (35000 + floor(random() * 120001)::integer) / 100.0;
            INSERT INTO product (product_name, product_category_id, price, restaurant_id,
                                 photo_url, status, description)
            VALUES (dish_names[recipe_index], category_ids[1 + (kitchen + menu_slot - 2) % value],
                    item_price, restaurant_ids[kitchen],
                    CASE WHEN (kitchen + menu_slot) % 3 <> 0
                         THEN 'https://foodexpress.example/menu/' || md5(random()::text) || '.jpg' END,
                    product_states[greatest(1, menu_slot - 2)],
                    'Подача: ' || recipe_notes[1 + (recipe_index - 1) % cardinality(recipe_notes)])
            RETURNING product_id INTO new_id;
            menu_ids[kitchen][menu_slot] := new_id;
            menu_prices[kitchen][menu_slot] := item_price;
        END LOOP;
    END LOOP;

    kitchen_offset := floor(random() * value)::integer;
    FOR person IN 1..value LOOP
        FOR wave IN 1..5 LOOP
            -- Первые два заказа доставлены, последние три представляют разные исходы.
            state := order_states[CASE wave WHEN 1 THEN 4 WHEN 2 THEN 4 WHEN 3 THEN 1
                WHEN 4 THEN 2 + (person - 1) % 2 ELSE 5 END];
            pay_state := pay_states[CASE WHEN wave <= 2 THEN 2 WHEN wave = 5 THEN 3 ELSE 1 END];

            address_no := (person - 1) * 4 + least(wave, 4);
            IF wave = 5 AND value > 1 THEN
                address_no := (person % value) * 4 + 1 + (person - 1) % 2;
            END IF;
            restaurant_no := 1 + (person + wave + kitchen_offset - 2) % value;
            courier_no := NULL;
            delivered := NULL;
            dispatch_month := NULL;

            IF wave <= 2 THEN
                courier_no := 1 + (person + wave + kitchen_offset - 2) % value;
                -- Крупная партия содержит несколько интенсивных смен. Объём
                -- совмещён с полным календарным месяцем, а назначение ограничено.
                IF value >= 100 AND wave = 1 AND person <= least(600, value::bigint * 3 / 5) THEN
                    courier_no := 1;
                    dispatch_month := current_month - interval '1 month';
                ELSIF value >= 100 AND wave = 1 AND person <= least(780, value::bigint * 39 / 50) THEN
                    courier_no := 2;
                    dispatch_month := current_month - interval '2 months';
                ELSIF value >= 100 AND wave = 2 AND person <= least(300, value::bigint * 3 / 10) THEN
                    courier_no := 3;
                    dispatch_month := current_month - interval '2 months';
                ELSIF wave = 1 AND dismissal_dates[courier_no] IS NOT NULL THEN
                    dispatch_month := date_trunc('month', dismissal_dates[courier_no]::timestamp);
                END IF;

                available_from := greatest(window_start, hire_dates[courier_no]::timestamp, dispatch_month);
                available_to := least(run_time, dismissal_dates[courier_no]::timestamp,
                                      dispatch_month + interval '1 month' - interval '1 microsecond');
                placed := available_from + random() * (greatest(available_from, available_to - interval '75 minutes')
                                                        - available_from);
                delivered := least(available_to, placed + make_interval(mins => 20 + floor(random() * 45)::integer));
                menu_limit := 5;
            ELSE
                -- Нынешние заказы берут позиции только из действующего меню.
                IF restaurant_no % 3 = 0 THEN
                    restaurant_no := active_restaurants[1 + (person + wave - 2) % cardinality(active_restaurants)];
                END IF;
                IF state = order_states[3] THEN
                    -- Доставка у каждого второго клиента. Один курьер на один текущий маршрут.
                    courier_no := active_couriers[person / 2];
                ELSIF state = order_states[2] AND person % 3 = 0 AND cardinality(busy_couriers) > 0 THEN
                    courier_no := busy_couriers[1 + (person + wave - 2) % cardinality(busy_couriers)];
                END IF;
                placed := run_time - random() * interval '3 days';
                menu_limit := 3;
            END IF;

            slots := (ARRAY[1,2,3,4,5])[1:menu_limit];
            item_count := 1 + (person + wave - 2) % menu_limit;
            unit_prices := ARRAY[]::numeric[];
            quantities := ARRAY[]::numeric[];
            order_value := 0;
            -- Частичное перемешивание: каждое блюдо берётся максимум один раз.
            FOR item IN 1..item_count LOOP
                pick := item + floor(random() * (menu_limit - item + 1))::integer;
                tmp_slot := slots[pick];
                slots[pick] := slots[item];
                slots[item] := tmp_slot;
                item_price := menu_prices[restaurant_no][tmp_slot];
                unit_prices := array_append(unit_prices, item_price);
                quantities := array_append(quantities, (ARRAY[0.5,1,1,2,3])[1 + floor(random() * 5)::integer]);
                order_value := order_value + quantities[item] * item_price;
            END LOOP;
            IF round(order_value, 2) < 909.09 THEN
                item_price := ceil((909.09 - order_value) / unit_prices[1]);
                quantities[1] := quantities[1] + item_price;
                order_value := order_value + item_price * unit_prices[1];
            END IF;

            INSERT INTO "order" (courier_id, client_id, address_id, restaurant_id, order_timestamp,
                                 delivery_timestamp, order_amount, status, pay_status, description)
            VALUES (courier_ids[courier_no], client_ids[person], delivery_addresses[address_no],
                    restaurant_ids[restaurant_no], placed, delivered, round(order_value, 2), state, pay_state,
                    (ARRAY['Вручить у двери','Позвонить по прибытии','Доставка к обеду','Передать лично','Заказ отменён'])[wave])
            RETURNING order_id, total_amount INTO order_key, total;
            batch_orders := array_append(batch_orders, order_key);

            INSERT INTO order_structure (order_id, product_id, quantity, unit_price)
            SELECT order_key, menu_ids[restaurant_no][slots[item]], quantities[item], unit_prices[item]
            FROM generate_series(1, item_count) AS item;

            -- Ноль попыток, обработка, ошибка, успех и ошибка с повторным успехом.
            IF wave IN (2, 4, 5) THEN
                INSERT INTO payment (order_id, payment_type, amount, transaction_reference, transaction_timestamp, status)
                SELECT order_key, payment_types[1 + floor(random() * cardinality(payment_types))::integer],
                       total, 'FX-' || order_key || '-' || attempt,
                       least(placed + attempt * interval '2 minutes', run_time, delivered),
                       payment_states[CASE WHEN wave = 4 THEN 3 ELSE 2 END]
                FROM generate_series(1, CASE WHEN wave = 5 THEN 1 + floor(random() * 3)::integer ELSE 1 END) AS attempt;
            END IF;
            IF wave IN (1, 2) THEN
                INSERT INTO payment (order_id, payment_type, amount, transaction_reference, transaction_timestamp, status)
                VALUES (order_key, payment_types[CASE WHEN wave = 2 THEN 2
                                                   ELSE 1 + floor(random() * cardinality(payment_types))::integer END],
                        total, 'FX-' || order_key || '-2',
                        CASE WHEN wave = 2 THEN delivered ELSE least(placed + interval '5 minutes', delivered) END,
                        payment_states[1]);
            END IF;

            IF wave <= 2 THEN
                reviewed_at := least(run_time, delivered + make_interval(hours => 1 + floor(random() * 24)::integer));
                INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id,
                                    description, photo_url, rating)
                SELECT client_ids[person], reviewed_at, target.entity_id, review_types[target.kind], order_key,
                       target.description,
                       CASE WHEN (person + wave + target.kind) % 4 = 0
                            THEN 'https://foodexpress.example/review/' || md5(random()::text) || '.jpg' END,
                       1 + floor(random() * 5)::integer
                FROM (VALUES
                    (1, menu_ids[restaurant_no][slots[1]], 'Оценка вкуса и подачи'),
                    (2, restaurant_ids[restaurant_no], 'Впечатление от кухни'),
                    (3, order_key, 'Оценка времени и упаковки')
                ) AS target(kind, entity_id, description)
                WHERE target.kind <= CASE wave WHEN 1 THEN 3 ELSE 2 END;
            END IF;
        END LOOP;
    END LOOP;

    -- Среднее по всем отзывам об объектах текущей партии, включая случаи
    -- нескольких отзывов. Для объектов без отзывов исходный рейтинг остаётся NULL.
    UPDATE product p SET rating = ratings.average
    FROM (
        SELECT entity_id, round(avg(rating), 2) AS average
        FROM review WHERE entity_type = review_types[1] AND entity_id = ANY(menu_ids)
        GROUP BY entity_id
    ) AS ratings WHERE p.product_id = ratings.entity_id;

    UPDATE restaurant r SET rating = ratings.average
    FROM (
        SELECT entity_id, round(avg(rating), 2) AS average
        FROM review WHERE entity_type = review_types[2] AND entity_id = ANY(restaurant_ids)
        GROUP BY entity_id
    ) AS ratings WHERE r.restaurant_id = ratings.entity_id;

    -- Один агрегат по доставленным заказам партии. Как в FOOD-107/108,
    -- календарный месяц определяется временем оформления, а не временем вручения.
    WITH delivered_by_month AS (
        SELECT courier_id, date_trunc('month', order_timestamp) AS month_start,
               count(*) AS deliveries, sum(commission) AS earned
        FROM "order" WHERE order_id = ANY(batch_orders) AND status = order_states[4]
        GROUP BY courier_id, date_trunc('month', order_timestamp)
    ), monthly AS (
        SELECT c.courier_id, c.dismissal_date, m.month_start, coalesce(d.earned, 0) AS earned,
               CASE WHEN coalesce(d.deliveries, 0) <= 150 THEN 0.1
                    WHEN d.deliveries <= 250 THEN 0.2
                    WHEN d.deliveries <= 500 THEN 0.3 ELSE 0.5 END AS next_rate
        FROM courier c
        CROSS JOIN generate_series(first_month, current_month, interval '1 month') AS m(month_start)
        LEFT JOIN delivered_by_month d ON d.courier_id = c.courier_id AND d.month_start = m.month_start
        WHERE c.courier_id = ANY(courier_ids)
    ), rates AS (
        SELECT monthly.*, lag(next_rate, 1, 0.1) OVER (PARTITION BY courier_id ORDER BY month_start) AS used_rate
        FROM monthly
    ), inserted_pay AS (
        INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
        SELECT extract(year FROM m.month_start), extract(month FROM m.month_start), m.courier_id,
               round(m.earned * effective.used_rate, 2), effective.used_rate
        FROM rates m
        JOIN rates effective ON effective.courier_id = m.courier_id
         AND effective.month_start = least(m.month_start, date_trunc('month', m.dismissal_date::timestamp))
    )
    UPDATE courier c
    SET coefficient = CASE WHEN c.dismissal_date IS NULL THEN r.next_rate ELSE r.used_rate END
    FROM rates r
    WHERE c.courier_id = r.courier_id
      AND r.month_start = coalesce(date_trunc('month', c.dismissal_date::timestamp), current_month);
END;
$$;
