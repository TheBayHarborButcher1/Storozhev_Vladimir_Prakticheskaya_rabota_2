-- FOOD-105: keep denormalized display ratings synchronized with review.
CREATE OR REPLACE FUNCTION storozhev_food.rating_change()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        IF OLD.entity_type = 'блюдо' THEN
            UPDATE product p
               SET rating = (SELECT round(avg(r.rating), 2)
                             FROM review r
                             WHERE r.entity_type = 'блюдо' AND r.entity_id = OLD.entity_id)
             WHERE p.product_id = OLD.entity_id;
        ELSIF OLD.entity_type = 'ресторан' THEN
            UPDATE restaurant rest
               SET rating = (SELECT round(avg(r.rating), 2)
                             FROM review r
                             WHERE r.entity_type = 'ресторан' AND r.entity_id = OLD.entity_id)
             WHERE rest.restaurant_id = OLD.entity_id;
        END IF;
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        IF NEW.entity_type = 'блюдо' THEN
            UPDATE product p
               SET rating = (SELECT round(avg(r.rating), 2)
                             FROM review r
                             WHERE r.entity_type = 'блюдо' AND r.entity_id = NEW.entity_id)
             WHERE p.product_id = NEW.entity_id;
        ELSIF NEW.entity_type = 'ресторан' THEN
            UPDATE restaurant rest
               SET rating = (SELECT round(avg(r.rating), 2)
                             FROM review r
                             WHERE r.entity_type = 'ресторан' AND r.entity_id = NEW.entity_id)
             WHERE rest.restaurant_id = NEW.entity_id;
        END IF;
    END IF;
    RETURN NULL; -- AFTER ROW trigger does not modify the review row.
END;
$$;

DROP TRIGGER IF EXISTS review_rating_change ON storozhev_food.review;
CREATE TRIGGER review_rating_change
    AFTER INSERT OR UPDATE OR DELETE ON storozhev_food.review
    FOR EACH ROW EXECUTE FUNCTION storozhev_food.rating_change();
