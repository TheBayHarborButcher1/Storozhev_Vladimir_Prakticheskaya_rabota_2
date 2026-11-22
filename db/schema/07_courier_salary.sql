-- FOOD-107: salary for the current calendar month; next-month rate is stored
-- in courier.coefficient only for non-dismissed couriers.
CREATE OR REPLACE PROCEDURE storozhev_food.courier_salary()
LANGUAGE plpgsql
SET search_path TO pg_catalog, storozhev_food
AS $$
DECLARE
    v_start timestamp := date_trunc('month', localtimestamp);
    v_end timestamp := date_trunc('month', localtimestamp) + interval '1 month';
    v_year integer := extract(year FROM localtimestamp)::integer;
    v_month integer := extract(month FROM localtimestamp)::integer;
    rec record;
    v_deliveries bigint;
    v_commissions numeric;
    v_used_coefficient numeric;
    v_next_coefficient numeric;
BEGIN
    FOR rec IN
        SELECT c.courier_id, c.status, c.coefficient
        FROM courier c
        ORDER BY c.courier_id
        FOR UPDATE
    LOOP
        SELECT count(*), coalesce(sum(o.commission), 0)
          INTO v_deliveries, v_commissions
          FROM "order" o
         WHERE o.courier_id = rec.courier_id
           AND o.status = 'доставлен'
           AND o.order_timestamp >= v_start
           AND o.order_timestamp < v_end;

        -- Repeated calls in the same month must retain the coefficient used
        -- for that month, even after courier.coefficient has been updated.
        SELECT cp.coefficient_used INTO v_used_coefficient
          FROM courier_pay cp
         WHERE cp.year = v_year AND cp.month = v_month
           AND cp.courier_id = rec.courier_id;
        v_used_coefficient := coalesce(v_used_coefficient, rec.coefficient);

        INSERT INTO courier_pay (year, month, courier_id, amount, coefficient_used)
        VALUES (v_year, v_month, rec.courier_id,
                round(v_used_coefficient * v_commissions, 2), v_used_coefficient)
        ON CONFLICT (year, month, courier_id) DO UPDATE
           SET amount = EXCLUDED.amount,
               coefficient_used = EXCLUDED.coefficient_used;

        v_next_coefficient := CASE
            WHEN v_deliveries <= 150 THEN 0.1
            WHEN v_deliveries <= 250 THEN 0.2
            WHEN v_deliveries <= 500 THEN 0.3
            ELSE 0.5
        END;
        IF rec.status <> 'уволен' THEN
            UPDATE courier SET coefficient = v_next_coefficient
             WHERE courier_id = rec.courier_id;
        END IF;
    END LOOP;
END;
$$;
