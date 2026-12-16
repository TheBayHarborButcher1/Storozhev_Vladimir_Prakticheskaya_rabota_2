-- FOOD-105: пересчёт только различных затронутых целей.
CREATE OR REPLACE FUNCTION storozhev_food.rating_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
DECLARE
    old_type review_entity_type;
    old_id uuid;
    new_type review_entity_type;
    new_id uuid;
    target record;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF (OLD.entity_type, OLD.entity_id, OLD.rating) IS NOT DISTINCT FROM
           (NEW.entity_type, NEW.entity_id, NEW.rating) THEN
            RETURN NULL;
        END IF;
    END IF;

    IF TG_OP <> 'INSERT' THEN
        old_type := OLD.entity_type;
        old_id := OLD.entity_id;
    END IF;
    IF TG_OP <> 'DELETE' THEN
        new_type := NEW.entity_type;
        new_id := NEW.entity_id;
    END IF;

    FOR target IN
        SELECT DISTINCT kind, entity_id
        FROM (VALUES (old_type, old_id), (new_type, new_id)) AS affected(kind, entity_id)
        WHERE kind IN ('блюдо', 'ресторан')
        ORDER BY kind, entity_id
    LOOP
        -- Блокировка до агрегации: после ожидания следующий SQL-оператор
        -- в READ COMMITTED видит уже зафиксированные отзывы конкурента.
        IF target.kind = 'блюдо' THEN
            PERFORM 1 FROM product WHERE product_id = target.entity_id FOR NO KEY UPDATE;
            UPDATE product
            SET rating = (SELECT round(avg(rating), 2) FROM review
                          WHERE entity_type = target.kind AND entity_id = target.entity_id)
            WHERE product_id = target.entity_id;
        ELSE
            PERFORM 1 FROM restaurant WHERE restaurant_id = target.entity_id FOR NO KEY UPDATE;
            UPDATE restaurant
            SET rating = (SELECT round(avg(rating), 2) FROM review
                          WHERE entity_type = target.kind AND entity_id = target.entity_id)
            WHERE restaurant_id = target.entity_id;
        END IF;
    END LOOP;
    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS review_rating_change ON storozhev_food.review;
CREATE TRIGGER review_rating_change
    AFTER INSERT OR UPDATE OF entity_type, entity_id, rating OR DELETE ON storozhev_food.review
    FOR EACH ROW EXECUTE FUNCTION storozhev_food.rating_change();
