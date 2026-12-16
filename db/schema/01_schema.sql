BEGIN;

CREATE SCHEMA storozhev_food;
SET LOCAL search_path TO storozhev_food, pg_catalog;

CREATE TYPE restaurant_status AS ENUM ('активен', 'неактивен');
CREATE TYPE product_status AS ENUM ('доступно', 'нет_в_наличии', 'архив');
CREATE TYPE courier_status AS ENUM ('свободен', 'занят', 'на_доставке', 'уволен');
CREATE TYPE order_status AS ENUM ('создан', 'готовится', 'в_доставке', 'доставлен', 'отменён');
CREATE TYPE order_pay_status AS ENUM ('ожидает', 'оплачен', 'ошибка');
CREATE TYPE payment_status AS ENUM ('успех', 'ошибка', 'в_обработке');
CREATE TYPE payment_type AS ENUM ('карта', 'наличные', 'безнал');
CREATE TYPE review_entity_type AS ENUM ('блюдо', 'ресторан', 'заказ');

CREATE TABLE client (
    client_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    login varchar(64) NOT NULL,
    password varchar(32) NOT NULL,
    phone_number varchar(32) NOT NULL,
    CONSTRAINT client_login_key UNIQUE (login),
    CONSTRAINT client_phone_key UNIQUE (phone_number),
    CONSTRAINT client_login_present CHECK (login ~ '[^[:space:]]'),
    CONSTRAINT client_phone_present CHECK (phone_number ~ '[^[:space:]]'),
    CONSTRAINT client_password_md5 CHECK (password ~ '^[0-9A-Fa-f]{32}$')
);

CREATE TABLE address (
    address_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    street varchar(120) NOT NULL,
    house_number varchar(24) NOT NULL,
    apartment_office varchar(24),
    CONSTRAINT address_street_present CHECK (street ~ '[^[:space:]]'),
    CONSTRAINT address_house_present CHECK (house_number ~ '[^[:space:]]'),
    CONSTRAINT address_unit_present CHECK (apartment_office ~ '[^[:space:]]')
);

CREATE UNIQUE INDEX address_with_unit_key ON address (street, house_number, apartment_office)
    WHERE apartment_office IS NOT NULL;
CREATE UNIQUE INDEX address_without_unit_key ON address (street, house_number)
    WHERE apartment_office IS NULL;

CREATE TABLE client_address (
    client_id uuid NOT NULL,
    address_id uuid NOT NULL,
    PRIMARY KEY (client_id, address_id),
    CONSTRAINT client_address_client_fk FOREIGN KEY (client_id) REFERENCES client (client_id)
        ON DELETE CASCADE,
    CONSTRAINT client_address_address_fk FOREIGN KEY (address_id) REFERENCES address (address_id)
);

CREATE TABLE restaurant (
    restaurant_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    restaurant_name varchar(120) NOT NULL,
    address_id uuid NOT NULL,
    description text NOT NULL,
    work_start time NOT NULL,
    work_end time NOT NULL,
    inn varchar(12) NOT NULL,
    ogrn varchar(13) NOT NULL,
    settlement_account varchar(20) NOT NULL,
    rating numeric(3,2),
    status restaurant_status NOT NULL,
    CONSTRAINT restaurant_address_key UNIQUE (address_id),
    CONSTRAINT restaurant_inn_key UNIQUE (inn),
    CONSTRAINT restaurant_ogrn_key UNIQUE (ogrn),
    CONSTRAINT restaurant_address_fk FOREIGN KEY (address_id) REFERENCES address (address_id),
    CONSTRAINT restaurant_name_present CHECK (restaurant_name ~ '[^[:space:]]'),
    CONSTRAINT restaurant_description_present CHECK (description ~ '[^[:space:]]'),
    CONSTRAINT restaurant_inn_format CHECK (inn ~ '^([0-9]{10}|[0-9]{12})$'),
    CONSTRAINT restaurant_ogrn_format CHECK (ogrn ~ '^[0-9]{13}$'),
    CONSTRAINT restaurant_account_format CHECK (settlement_account ~ '^[0-9]{20}$'),
    CONSTRAINT restaurant_work_hours CHECK (work_end > work_start),
    CONSTRAINT restaurant_rating_range CHECK (rating BETWEEN 0 AND 5)
);

CREATE TABLE courier (
    courier_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    last_name varchar(80) NOT NULL,
    first_name varchar(80) NOT NULL,
    patronymic varchar(80),
    phone_number varchar(32) NOT NULL,
    status courier_status NOT NULL,
    hire_date date NOT NULL,
    dismissal_date date,
    coefficient numeric(4,3) NOT NULL DEFAULT 0.1,
    CONSTRAINT courier_last_name_present CHECK (last_name ~ '[^[:space:]]'),
    CONSTRAINT courier_first_name_present CHECK (first_name ~ '[^[:space:]]'),
    CONSTRAINT courier_patronymic_present CHECK (patronymic ~ '[^[:space:]]'),
    CONSTRAINT courier_phone_present CHECK (phone_number ~ '[^[:space:]]'),
    CONSTRAINT courier_dismissal_required CHECK (status <> 'уволен' OR dismissal_date IS NOT NULL),
    CONSTRAINT courier_dismissal_order CHECK (dismissal_date >= hire_date),
    CONSTRAINT courier_coefficient_range CHECK (coefficient BETWEEN 0.1 AND 0.5)
);

CREATE TABLE courier_pay (
    year integer NOT NULL,
    month integer NOT NULL,
    courier_id uuid NOT NULL,
    amount numeric(8,2) NOT NULL,
    coefficient_used numeric(4,3) NOT NULL,
    PRIMARY KEY (year, month, courier_id),
    CONSTRAINT courier_pay_courier_fk FOREIGN KEY (courier_id) REFERENCES courier (courier_id),
    CONSTRAINT courier_pay_month_range CHECK (month BETWEEN 1 AND 12),
    CONSTRAINT courier_pay_amount_range CHECK (amount >= 0 AND amount <> 'NaN'::numeric),
    CONSTRAINT courier_pay_coefficient_range CHECK (coefficient_used BETWEEN 0.1 AND 0.5)
);

CREATE TABLE product_category (
    product_category_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_category_name varchar(100) NOT NULL,
    CONSTRAINT product_category_name_present CHECK (product_category_name ~ '[^[:space:]]')
);

CREATE TABLE product (
    product_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    product_name varchar(120) NOT NULL,
    product_category_id uuid NOT NULL,
    price numeric(6,2) NOT NULL,
    restaurant_id uuid NOT NULL,
    photo_url text,
    rating numeric(3,2),
    status product_status NOT NULL,
    description text NOT NULL,
    CONSTRAINT product_category_fk FOREIGN KEY (product_category_id)
        REFERENCES product_category (product_category_id),
    CONSTRAINT product_restaurant_fk FOREIGN KEY (restaurant_id) REFERENCES restaurant (restaurant_id),
    CONSTRAINT product_name_present CHECK (product_name ~ '[^[:space:]]'),
    CONSTRAINT product_description_present CHECK (description ~ '[^[:space:]]'),
    CONSTRAINT product_photo_present CHECK (photo_url ~ '[^[:space:]]'),
    CONSTRAINT product_price_range CHECK (price >= 0 AND price <> 'NaN'::numeric),
    CONSTRAINT product_rating_range CHECK (rating BETWEEN 0 AND 5)
);

CREATE TABLE "order" (
    order_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    courier_id uuid,
    client_id uuid NOT NULL,
    address_id uuid NOT NULL,
    restaurant_id uuid NOT NULL,
    order_timestamp timestamp NOT NULL,
    delivery_timestamp timestamp,
    order_amount numeric(7,2) NOT NULL,
    commission numeric(7,2) GENERATED ALWAYS AS (round(order_amount * 0.10, 2)) STORED NOT NULL,
    total_amount numeric(8,2) GENERATED ALWAYS AS (order_amount + round(order_amount * 0.10, 2)) STORED NOT NULL,
    status order_status NOT NULL,
    pay_status order_pay_status NOT NULL DEFAULT 'ожидает',
    description text NOT NULL,
    CONSTRAINT order_courier_fk FOREIGN KEY (courier_id) REFERENCES courier (courier_id),
    CONSTRAINT order_client_fk FOREIGN KEY (client_id) REFERENCES client (client_id),
    CONSTRAINT order_address_fk FOREIGN KEY (address_id) REFERENCES address (address_id),
    CONSTRAINT order_client_address_fk FOREIGN KEY (client_id, address_id)
        REFERENCES client_address (client_id, address_id),
    CONSTRAINT order_restaurant_fk FOREIGN KEY (restaurant_id) REFERENCES restaurant (restaurant_id),
    CONSTRAINT order_client_key UNIQUE (order_id, client_id),
    CONSTRAINT order_amount_range CHECK (order_amount >= 0 AND order_amount <> 'NaN'::numeric),
    CONSTRAINT order_total_minimum CHECK (total_amount >= 1000),
    CONSTRAINT order_delivery_courier_required CHECK (
        status NOT IN ('в_доставке', 'доставлен') OR courier_id IS NOT NULL
    ),
    CONSTRAINT order_delivery_required CHECK ((status = 'доставлен') = (delivery_timestamp IS NOT NULL)),
    CONSTRAINT order_delivery_chronology CHECK (delivery_timestamp >= order_timestamp),
    CONSTRAINT order_description_present CHECK (description ~ '[^[:space:]]')
);

CREATE TABLE payment (
    payment_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    order_id uuid NOT NULL,
    payment_type payment_type NOT NULL,
    amount numeric(8,2) NOT NULL,
    transaction_reference text NOT NULL,
    transaction_timestamp timestamp NOT NULL,
    status payment_status NOT NULL,
    CONSTRAINT payment_order_fk FOREIGN KEY (order_id) REFERENCES "order" (order_id),
    CONSTRAINT payment_transaction_key UNIQUE (transaction_reference),
    CONSTRAINT payment_transaction_present CHECK (transaction_reference ~ '[^[:space:]]')
);

CREATE UNIQUE INDEX payment_one_success_key ON payment (order_id) WHERE status = 'успех';

CREATE TABLE order_structure (
    order_id uuid NOT NULL,
    product_id uuid NOT NULL,
    quantity numeric NOT NULL,
    unit_price numeric(6,2) NOT NULL,
    PRIMARY KEY (order_id, product_id),
    CONSTRAINT order_structure_order_fk FOREIGN KEY (order_id) REFERENCES "order" (order_id),
    CONSTRAINT order_structure_product_fk FOREIGN KEY (product_id) REFERENCES product (product_id),
    CONSTRAINT order_structure_quantity_range CHECK (quantity > 0 AND quantity < 'Infinity'::numeric),
    CONSTRAINT order_structure_unit_price_range CHECK (unit_price >= 0 AND unit_price <> 'NaN'::numeric)
);

CREATE TABLE review (
    review_id uuid PRIMARY KEY DEFAULT exts.uuid_generate_v4(),
    client_id uuid NOT NULL,
    review_timestamp timestamp NOT NULL,
    entity_id uuid NOT NULL,
    entity_type review_entity_type NOT NULL,
    order_id uuid NOT NULL,
    description text NOT NULL,
    photo_url text,
    rating numeric(3,2) NOT NULL,
    CONSTRAINT review_client_fk FOREIGN KEY (client_id) REFERENCES client (client_id),
    CONSTRAINT review_order_fk FOREIGN KEY (order_id) REFERENCES "order" (order_id),
    CONSTRAINT review_order_client_fk FOREIGN KEY (order_id, client_id)
        REFERENCES "order" (order_id, client_id),
    CONSTRAINT review_entity_key UNIQUE (order_id, entity_type, entity_id),
    CONSTRAINT review_order_target CHECK (entity_type <> 'заказ' OR entity_id = order_id),
    CONSTRAINT review_rating_range CHECK (rating BETWEEN 1 AND 5),
    CONSTRAINT review_description_present CHECK (description ~ '[^[:space:]]'),
    CONSTRAINT review_photo_present CHECK (photo_url ~ '[^[:space:]]')
);

-- Индексы для проверок по заказу и по блюду с изменившимся рестораном.
CREATE INDEX payment_order_idx ON payment (order_id);
CREATE INDEX order_structure_product_idx ON order_structure (product_id);

-- Новая позиция фиксирует цену и создаёт версию строки product. Это сериализует
-- выбор цены и проверку ресторана с параллельными изменениями меню.
CREATE FUNCTION capture_position_price() RETURNS trigger
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
DECLARE
    menu_price product.price%TYPE;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF (OLD.order_id, OLD.product_id) = (NEW.order_id, NEW.product_id) THEN
            IF NEW.unit_price IS DISTINCT FROM OLD.unit_price THEN
                RAISE EXCEPTION 'Цена существующей позиции зафиксирована'
                    USING ERRCODE = '23514', CONSTRAINT = 'order_structure_unit_price_fixed';
            END IF;
            RETURN NEW;
        END IF;

        -- UPDATE ключа создаёт новую привязку. Не переносим старый снимок цены.
        IF NEW.unit_price IS NOT DISTINCT FROM OLD.unit_price THEN
            NEW.unit_price := NULL;
        END IF;
    END IF;

    UPDATE product SET restaurant_id = restaurant_id WHERE product_id = NEW.product_id
    RETURNING price INTO menu_price;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Блюдо % для позиции заказа не существует', NEW.product_id
            USING ERRCODE = '23503', CONSTRAINT = 'order_structure_product_fk';
    END IF;

    IF NEW.unit_price IS NULL THEN
        NEW.unit_price := menu_price;
    ELSIF NEW.unit_price <> menu_price THEN
        RAISE EXCEPTION 'Цена новой позиции не совпадает с ценой блюда %', NEW.product_id
            USING ERRCODE = '23514', CONSTRAINT = 'order_structure_unit_price_matches_menu';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER order_structure_capture_price
    BEFORE INSERT OR UPDATE OF order_id, product_id, unit_price ON order_structure
    FOR EACH ROW EXECUTE FUNCTION capture_position_price();

CREATE FUNCTION check_product_restaurant() RETURNS trigger
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM product p
        JOIN order_structure os ON os.product_id = p.product_id
        JOIN "order" o ON o.order_id = os.order_id
        WHERE p.product_id = NEW.product_id AND o.restaurant_id <> p.restaurant_id
    ) THEN
        RAISE EXCEPTION 'Блюдо % принадлежит другому ресторану, чем его заказ', NEW.product_id
            USING ERRCODE = '23514', CONSTRAINT = 'order_structure_same_restaurant';
    END IF;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER product_check_restaurant
    AFTER UPDATE OF restaurant_id ON product
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW WHEN (OLD.restaurant_id IS DISTINCT FROM NEW.restaurant_id)
    EXECUTE FUNCTION check_product_restaurant();

CREATE FUNCTION check_order_integrity() RETURNS trigger
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
DECLARE
    order_ids uuid[];
    affected_order_id uuid;
    current_order "order"%ROWTYPE;
    expected_pay_status order_pay_status;
    expected_order_amount numeric;
BEGIN
    IF TG_OP = 'DELETE' THEN
        order_ids := ARRAY[OLD.order_id];
    ELSIF TG_OP = 'UPDATE' AND OLD.order_id IS DISTINCT FROM NEW.order_id THEN
        order_ids := ARRAY[OLD.order_id, NEW.order_id];
    ELSE
        order_ids := ARRAY[NEW.order_id];
    END IF;

    FOR affected_order_id IN
        SELECT id FROM unnest(order_ids) AS ids(id) ORDER BY id
    LOOP
        -- Новая версия сериализует изменения позиций, платежей и целей отзывов.
        UPDATE "order" AS o SET pay_status = o.pay_status
        WHERE o.order_id = affected_order_id
        RETURNING o.* INTO current_order;

        IF NOT FOUND THEN
            CONTINUE;
        END IF;

        SELECT round(sum(quantity * unit_price), 2) INTO expected_order_amount
        FROM order_structure WHERE order_id = affected_order_id;

        IF expected_order_amount IS NULL THEN
            RAISE EXCEPTION 'Заказ % должен содержать хотя бы одну позицию', affected_order_id
                USING ERRCODE = '23514', CONSTRAINT = 'order_requires_position';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM order_structure os
            JOIN product p ON p.product_id = os.product_id
            WHERE os.order_id = affected_order_id AND p.restaurant_id <> current_order.restaurant_id
        ) THEN
            RAISE EXCEPTION 'В заказе % есть блюдо другого ресторана', affected_order_id
                USING ERRCODE = '23514', CONSTRAINT = 'order_structure_same_restaurant';
        END IF;

        SELECT COALESCE(
                   CASE
                       WHEN bool_or(status = 'успех') THEN 'оплачен'
                       WHEN bool_and(status = 'ошибка') THEN 'ошибка'
                   END,
                   'ожидает'
               )::order_pay_status
        INTO expected_pay_status
        FROM payment WHERE order_id = affected_order_id;

        IF current_order.pay_status <> expected_pay_status THEN
            RAISE EXCEPTION 'Для заказа % статус оплаты должен быть «%»', affected_order_id, expected_pay_status
                USING ERRCODE = '23514', CONSTRAINT = 'order_pay_status_matches_payments';
        END IF;

        IF EXISTS (
            SELECT 1 FROM payment
            WHERE order_id = affected_order_id AND amount <> current_order.total_amount
        ) THEN
            RAISE EXCEPTION 'Сумма попытки оплаты не равна итогу заказа %', affected_order_id
                USING ERRCODE = '23514', CONSTRAINT = 'payment_matches_order_total';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM review r
            WHERE r.order_id = affected_order_id
              AND (
                  (r.entity_type = 'ресторан' AND r.entity_id <> current_order.restaurant_id)
                  OR (r.entity_type = 'блюдо' AND NOT EXISTS (
                      SELECT 1 FROM order_structure os
                      WHERE os.order_id = r.order_id AND os.product_id = r.entity_id
                  ))
              )
        ) THEN
            RAISE EXCEPTION 'Цель отзыва не входит в заказ %', affected_order_id
                USING ERRCODE = '23514', CONSTRAINT = 'review_target_in_order';
        END IF;

        IF current_order.order_amount <> expected_order_amount THEN
            RAISE EXCEPTION 'Стоимость заказа % должна равняться % по сохранённым ценам',
                affected_order_id, expected_order_amount
                USING ERRCODE = '23514', CONSTRAINT = 'order_amount_matches_positions';
        END IF;
    END LOOP;
    RETURN NULL;
END;
$$;

CREATE CONSTRAINT TRIGGER order_check_insert
    AFTER INSERT ON "order"
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION check_order_integrity();

CREATE CONSTRAINT TRIGGER order_check_update
    AFTER UPDATE ON "order"
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW WHEN (
        OLD.order_id IS DISTINCT FROM NEW.order_id
        OR OLD.restaurant_id IS DISTINCT FROM NEW.restaurant_id
        OR OLD.order_amount IS DISTINCT FROM NEW.order_amount
        OR OLD.pay_status IS DISTINCT FROM NEW.pay_status
    )
    EXECUTE FUNCTION check_order_integrity();

CREATE CONSTRAINT TRIGGER order_structure_check_order
    AFTER INSERT OR UPDATE OF order_id, product_id, quantity, unit_price OR DELETE ON order_structure
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION check_order_integrity();

CREATE CONSTRAINT TRIGGER payment_check_order
    AFTER INSERT OR UPDATE OF order_id, amount, status OR DELETE ON payment
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION check_order_integrity();

CREATE CONSTRAINT TRIGGER review_check_order_insert
    AFTER INSERT ON review
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION check_order_integrity();

CREATE CONSTRAINT TRIGGER review_check_order_update
    AFTER UPDATE ON review
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW WHEN (
        OLD.order_id IS DISTINCT FROM NEW.order_id
        OR OLD.entity_type IS DISTINCT FROM NEW.entity_type
        OR OLD.entity_id IS DISTINCT FROM NEW.entity_id
    )
    EXECUTE FUNCTION check_order_integrity();

-- TRUNCATE не вызывает строчные триггеры DELETE.
CREATE FUNCTION check_order_after_truncate() RETURNS trigger
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
BEGIN
    -- При фиксированном снимке новые заказы могут быть невидимы даже после блокировки TRUNCATE.
    IF current_setting('transaction_isolation') IN ('repeatable read', 'serializable') THEN
        RAISE EXCEPTION 'Для очистки в транзакции с фиксированным снимком используйте DELETE'
            USING ERRCODE = '0A000';
    END IF;
    IF TG_TABLE_NAME = 'order_structure' AND EXISTS (SELECT 1 FROM "order") THEN
        RAISE EXCEPTION 'Нельзя очистить все позиции, пока существуют заказы'
            USING ERRCODE = '23514', CONSTRAINT = 'order_requires_position';
    END IF;
    IF TG_TABLE_NAME = 'payment' AND EXISTS (SELECT 1 FROM "order" WHERE pay_status <> 'ожидает') THEN
        RAISE EXCEPTION 'Перед очисткой оплат нужно удалить заказы или изменить их статус оплаты'
            USING ERRCODE = '23514', CONSTRAINT = 'order_pay_status_matches_payments';
    END IF;
    RETURN NULL;
END;
$$;

CREATE TRIGGER order_structure_check_truncate
    AFTER TRUNCATE ON order_structure
    FOR EACH STATEMENT EXECUTE FUNCTION check_order_after_truncate();

CREATE TRIGGER payment_check_truncate
    AFTER TRUNCATE ON payment
    FOR EACH STATEMENT EXECUTE FUNCTION check_order_after_truncate();

COMMIT;
