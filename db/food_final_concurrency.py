import os
import subprocess
import time

base_env = dict(os.environ, PGCLIENTENCODING="UTF8")
psql = [os.environ.get("FOOD_TEST_PSQL", "psql"), "-X", "-w", "-qAt",
        "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"]
search_path = "SET search_path TO storozhev_food, pg_catalog;"
def uid(number):
    return f"'{number:032}'::uuid"
def run(sql):
    return subprocess.run(psql, input=search_path + sql, text=True, encoding="utf-8",
                          capture_output=True, timeout=15, env=base_env, check=True).stdout.strip()

def staged_session(label, sql):
    proc = subprocess.Popen(psql, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, encoding="utf-8", env=dict(base_env, PGAPPNAME=label))
    proc.stdin.write(search_path + sql + "\nSELECT 'ready';\n")
    proc.stdin.flush()
    assert proc.stdout.readline().strip() == "ready", proc.stderr.read()
    return proc

def race(test, a_sql, b_sql, b_pending, expected, observation, expected_observation):
    a = staged_session("food101_a", a_sql)
    b = staged_session("food101_b", b_sql)
    try:
        b.stdin.write(b_pending + "\nCOMMIT;\n")
        b.stdin.flush()
        for _ in range(60):
            if run("SELECT count(*) FROM pg_stat_activity WHERE application_name = 'food101_b' AND wait_event_type = 'Lock';") == "1":
                break
            time.sleep(0.05)
        else:
            raise AssertionError(f"{test}: lock was not observed")
        _, error_a = a.communicate("COMMIT;\n", timeout=10)
        _, error_b = b.communicate(timeout=10)
        assert a.returncode == 0, error_a
        if expected == "COMMIT":
            assert b.returncode == 0, error_b
            outcome = "COMMIT"
        else:
            outcome = error_b.split("ERROR:  ", 1)[1].split(":", 1)[0]
            assert b.returncode == 3 and outcome == expected, error_b
        actual = run(observation)
        assert actual == expected_observation, (test, actual, expected_observation)
        print(f"{test}|PASS|A=COMMIT; B={outcome}; {actual}; ожидание блокировки подтверждено")
    finally:
        for proc in (a, b):
            if proc.poll() is None:
                proc.kill()

order, main_dish, spare_dish, half_dish, buyer = map(uid, [21, 12, 11, 15, 2])
status_row = f'''
SELECT o.order_amount, (SELECT round(sum(quantity*unit_price),2) FROM order_structure WHERE order_id=o.order_id),
       (SELECT count(*) FROM review WHERE order_id=o.order_id)
FROM "order" o WHERE o.order_id={order};'''
for number, isolation, expected in [(1,"READ COMMITTED","23514"), (2,"REPEATABLE READ","40001")]:
    run(f'''BEGIN;
    INSERT INTO order_structure (order_id,product_id,quantity) VALUES ({order},{spare_dish},1);
    UPDATE "order" SET order_amount=2159.09 WHERE order_id={order};
    COMMIT;''')
    race(f"X0{number}",
         f'''BEGIN; DELETE FROM order_structure WHERE order_id={order} AND product_id={main_dish};
         UPDATE "order" SET order_amount=909.09 WHERE order_id={order}; SET CONSTRAINTS ALL IMMEDIATE;''',
         f'''BEGIN ISOLATION LEVEL {isolation};
         INSERT INTO review (client_id,review_timestamp,entity_id,entity_type,order_id,description,rating)
         VALUES ({buyer},localtimestamp,{main_dish},'блюдо',{order},'race',4);''',
         "", expected, status_row, "909.09|909.09|0")
    run(f'''BEGIN; DELETE FROM order_structure WHERE order_id={order} AND product_id={spare_dish};
    INSERT INTO order_structure (order_id,product_id,quantity) VALUES ({order},{main_dish},1);
    UPDATE "order" SET order_amount=1250 WHERE order_id={order}; COMMIT;''')

for number, isolation, expected in [(3,"READ COMMITTED","23514"), (4,"REPEATABLE READ","40001")]:
    race(f"X0{number}",
         f'''BEGIN; UPDATE order_structure SET quantity=2 WHERE order_id={order};
         UPDATE "order" SET order_amount=2500 WHERE order_id={order};''',
         f'''BEGIN ISOLATION LEVEL {isolation};
         INSERT INTO order_structure (order_id,product_id,quantity) VALUES ({order},{half_dish},1);''',
         f'''UPDATE "order" SET order_amount=1269.99 WHERE order_id={order};''',
         expected, status_row, "2500.00|2500.00|0")
    run(f'''BEGIN; UPDATE order_structure SET quantity=1 WHERE order_id={order};
    UPDATE "order" SET order_amount=1250 WHERE order_id={order}; COMMIT;''')

menu_item, owner, address, restaurant = map(uid,[14,1,3,7])
for number, isolation, price, amount, expected in [
    (5,"READ COMMITTED",800,1600,"COMMIT"), (6,"REPEATABLE READ",850,1600,"40001")
]:
    new_order = uid(90+number)
    race(f"X0{number}",
         f'''BEGIN; UPDATE product SET price={price} WHERE product_id={menu_item};''',
         f'''BEGIN ISOLATION LEVEL {isolation};
         INSERT INTO "order" (order_id,client_id,address_id,restaurant_id,order_timestamp,order_amount,status,description)
         VALUES ({new_order},{owner},{address},{restaurant},localtimestamp,{amount},'создан','race');''',
         f'''INSERT INTO order_structure (order_id,product_id,quantity) VALUES ({new_order},{menu_item},2);''',
         expected,
         f'''SELECT p.price,
          (SELECT unit_price FROM order_structure WHERE order_id={uid(23)}),
          (SELECT unit_price FROM order_structure WHERE order_id={new_order}),
          (SELECT order_amount FROM "order" WHERE order_id={new_order})
          FROM product p WHERE p.product_id={menu_item};''',
         "800.00|500.00|800.00|1600.00" if number == 5 else "850.00|500.00||")


x07 = run("""
BEGIN;
CREATE TEMP TABLE previous AS SELECT restaurant_id FROM storozhev_food.restaurant;
CALL storozhev_food.insert_test_data(2);
CALL storozhev_food.insert_test_data(2);
SET CONSTRAINTS ALL IMMEDIATE;
WITH r AS (
 SELECT r.* FROM storozhev_food.restaurant r
 WHERE NOT EXISTS(SELECT 1 FROM previous p WHERE p.restaurant_id=r.restaurant_id)
), o AS (
 SELECT o.* FROM storozhev_food."order" o JOIN r USING(restaurant_id)
)
SELECT (SELECT count(*) FROM r), (SELECT count(DISTINCT inn) FROM r),
       (SELECT count(DISTINCT ogrn) FROM r), count(*),
       count(*) FILTER(WHERE o.order_amount=(SELECT round(sum(quantity*unit_price),2)
                 FROM storozhev_food.order_structure WHERE order_id=o.order_id))
FROM o;
ROLLBACK;
""")
assert x07 == "4|4|4|20|20", x07
print("X07|PASS|"+x07)
x08 = run("""
SELECT (SELECT count(*) FROM storozhev_food.payment WHERE order_id = '00000000-0000-0000-0000-000000000023'),
       (SELECT count(*) FROM storozhev_food.payment WHERE order_id = '00000000-0000-0000-0000-000000000020'),
       (SELECT count(*) FROM storozhev_food.payment WHERE order_id = '00000000-0000-0000-0000-000000000020' AND status='успех');
""")
assert x08 == "0|2|1", x08
print("X08|PASS|"+x08)
