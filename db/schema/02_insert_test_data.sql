CREATE OR REPLACE PROCEDURE storozhev_food.insert_test_data(value integer)
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
DECLARE
    run_time timestamp := localtimestamp;
    first_month date := (date_trunc('month', run_time) - interval '5 months')::date;
    hired_on date := greatest(first_month, run_time::date - 179);
    dishes text[] := ARRAY['Борщ', 'Пельмени', 'Вареники', 'Плов', 'Сырники'];
    streets text[] := ARRAY['Садовая', 'Лесная', 'Центральная', 'Набережная', 'Советская'];
    buyer uuid;
    rider uuid;
    kitchen uuid;
    category uuid;
    addresses uuid[];
    items uuid[];
    prices numeric[];
    orders uuid[];
    new_id uuid;
    phone text;
    item_price numeric;
    next_item int;
    placed timestamp;
    delivered timestamp;
    state order_status;
    total numeric;
    score numeric;
    period_start date;
    delivery_count bigint;
    earned_commission numeric;
    rate numeric;
BEGIN
    IF value IS NULL OR value <= 0 THEN
        RAISE EXCEPTION 'Размер партии должен быть положительным целым числом'
            USING ERRCODE = '22023';
    END IF;

    FOR batch_row IN 1..value LOOP
        buyer := exts.uuid_generate_v4();
        LOOP
            phone := '+7' || lpad(floor(random() * 10000000000)::bigint::text, 10, '0');
            INSERT INTO client (client_id, login, password, phone_number)
            VALUES (buyer, 'клиент_' || buyer, md5(random()::text), phone)
            ON CONFLICT (phone_number) DO NOTHING;
            EXIT WHEN FOUND;
        END LOOP;

        INSERT INTO courier (fio, phone_number, status, hire_date)
        VALUES ((ARRAY['Анна Волкова', 'Иван Крылов', 'Мария Соколова'])[1 + floor(random()*3)::int],
                '+7' || lpad(floor(random()*10000000000)::bigint::text, 10, '0'),
                (enum_range(NULL::courier_status))[1 + floor(random()*3)::int], hired_on)
        RETURNING courier_id INTO rider;
        INSERT INTO product_category (product_category_name)
        VALUES ('Домашняя кухня') RETURNING product_category_id INTO category;

        addresses := ARRAY[]::uuid[];
        FOR slot IN 1..5 LOOP
            LOOP
                INSERT INTO address (street, house_number, apartment_office)
                VALUES (streets[slot] || ', квартал ' || (1 + floor(random()*10000)::int),
                        (1 + floor(random()*300)::int)::text,
                        CASE WHEN slot > 1 THEN (1 + floor(random()*150)::int)::text END)
                ON CONFLICT DO NOTHING RETURNING address_id INTO new_id;
                EXIT WHEN FOUND;
            END LOOP;
            addresses := array_append(addresses, new_id);
            IF slot > 1 THEN
                INSERT INTO client_address (client_id, address_id) VALUES (buyer, new_id);
            END IF;
        END LOOP;
        INSERT INTO restaurant (restaurant_name, address_id, description, work_start, work_end, company_details, status)
        VALUES ('Кухня на Садовой', addresses[1], 'Ресторан домашней кухни', '08:00', '22:00',
                'ООО «Кухня на Садовой»', (enum_range(NULL::restaurant_status))[1])
        RETURNING restaurant_id INTO kitchen;

        items := ARRAY[]::uuid[];
        prices := ARRAY[]::numeric[];
        FOR slot IN 1..5 LOOP
            item_price := (40000 + floor(random()*50000)::int) / 100.0;
            INSERT INTO product (product_name, product_category_id, price, restaurant_id, status, description)
            VALUES (dishes[slot], category, item_price, kitchen, (enum_range(NULL::product_status))[1],
                    'Приготовлено по рецепту ресторана')
            RETURNING product_id INTO new_id;
            items := array_append(items, new_id);
            prices := array_append(prices, item_price);
        END LOOP;

        orders := ARRAY[]::uuid[];
        FOR slot IN 1..5 LOOP
            next_item := slot % 5 + 1;
            placed := hired_on::timestamp + random() * (run_time - hired_on::timestamp);
            state := (enum_range(NULL::order_status))[
                CASE WHEN slot <= 3 THEN 4 ELSE (ARRAY[1,2,3,5])[1 + floor(random()*4)::int] END
            ];
            delivered := CASE WHEN state = 'доставлен' THEN least(placed + interval '35 minutes',
                run_time, date_trunc('month', placed) + interval '1 month - 1 microsecond') END;
            INSERT INTO "order" (courier_id, client_id, address_id, restaurant_id, order_timestamp,
                                 delivery_timestamp, order_amount, status, pay_status, description)
            VALUES (rider, buyer, addresses[2 + (slot-1)%4], kitchen, placed, delivered,
                    round(2 * prices[slot] + 0.5 * prices[next_item], 2), state,
                    (enum_range(NULL::order_pay_status))[2], 'Доставка по адресу клиента')
            RETURNING order_id, total_amount INTO new_id, total;
            orders := array_append(orders, new_id);
            INSERT INTO order_structure (order_id, product_id, quantity)
            VALUES (new_id, items[slot], 2), (new_id, items[next_item], 0.5);
            INSERT INTO payment (order_id, payment_type, amount, transaction_reference, transaction_timestamp, status)
            VALUES (new_id, (enum_range(NULL::payment_type))[1 + floor(random()*3)::int],
                    total, 'TX-' || new_id, placed, (enum_range(NULL::payment_status))[1]);

            -- Три доставленных заказа дают пять разных пар «заказ, объект отзыва».
            IF slot <= 3 THEN
                score := 1 + floor(random()*5)::int;
                INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id, description, rating)
                VALUES (buyer, delivered, items[slot], (enum_range(NULL::review_entity_type))[1],
                        new_id, 'Оценка блюда после доставки', score);
                UPDATE product SET rating = score WHERE product_id = items[slot];
                IF slot = 1 THEN
                    INSERT INTO review (client_id, review_timestamp, entity_id, entity_type, order_id, description, rating)
                    VALUES (buyer, delivered, kitchen, (enum_range(NULL::review_entity_type))[2],
                            new_id, 'Оценка кухни ресторана', score),
                           (buyer, delivered, new_id, (enum_range(NULL::review_entity_type))[3],
                            new_id, 'Оценка доставки заказа', score);
                    UPDATE restaurant SET rating = score WHERE restaurant_id = kitchen;
                END IF;
            END IF;
        END LOOP;

        rate := 0.1;
        FOR month_offset IN 0..5 LOOP
            period_start := (first_month + make_interval(months => month_offset))::date;
            SELECT count(*), coalesce(sum(commission), 0) INTO delivery_count, earned_commission
            FROM "order"
            WHERE order_id = ANY(orders) AND status = 'доставлен'
              AND order_timestamp >= period_start AND order_timestamp < period_start + interval '1 month';
            INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
            VALUES (extract(year FROM period_start), extract(month FROM period_start), rider,
                    round(rate * earned_commission, 2), rate);
            rate := CASE WHEN delivery_count <= 150 THEN 0.1 WHEN delivery_count <= 250 THEN 0.2
                         WHEN delivery_count <= 500 THEN 0.3 ELSE 0.5 END;
        END LOOP;
        UPDATE courier SET coefficient = rate WHERE courier_id = rider;
    END LOOP;
END;
$$;
