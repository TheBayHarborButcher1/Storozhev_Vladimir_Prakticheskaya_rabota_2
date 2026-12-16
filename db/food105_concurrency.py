"""Two psql sessions against a dedicated FOOD-105 fixture database.

Deploy 01/05, then psql -v concurrency_setup=1 -f db/food105_validation.sql.
Set PGHOST, PGPORT, PGDATABASE and PGUSER for the test database before running.
No credentials are needed by this script beyond the normal psql environment.
"""
import argparse
from contextlib import ExitStack
import os
import subprocess
import time


def uuid(number):
    return f"'{number:032}'::uuid"


def insert(number, order, rating):
    return f"""
INSERT INTO review (review_id,client_id,review_timestamp,entity_id,entity_type,order_id,description,rating)
VALUES ({uuid(number)},{uuid(1)},localtimestamp,{uuid(7)},'блюдо',{uuid(order)},'FOOD105 race',{rating});"""


def update(number, rating):
    return f"UPDATE review SET rating={rating} WHERE review_id={uuid(number)};"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--psql", default="psql")
    parser.add_argument("--legacy", action="store_true", help="reproduce the old INSERT race only")
    args = parser.parse_args()
    command = [args.psql, "-X", "-w", "-qAt", "-v", "ON_ERROR_STOP=1", "-v", "VERBOSITY=verbose"]
    env = dict(os.environ, PGCLIENTENCODING="UTF8")
    prefix = "SET search_path TO storozhev_food, pg_catalog; SET statement_timeout TO '12s';\n"

    def run(sql):
        return subprocess.run(command, input=prefix + sql, text=True, encoding="utf-8",
                              capture_output=True, timeout=18, env=env, check=True).stdout.strip()

    if run("SELECT current_database() LIKE 'food105_%' AND count(*)=0 FROM review;") != "t":
        raise SystemExit("Use an empty review table in a dedicated food105_* fixture database.")
    observed = f"""SELECT p.rating,
        (SELECT round(avg(rating),2) FROM review WHERE entity_type='блюдо' AND entity_id=p.product_id)
        FROM product p WHERE p.product_id={uuid(7)};"""

    def prepare_session(stack, name, isolation, sql):
        process = stack.enter_context(subprocess.Popen(
            command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, encoding="utf-8", env=dict(env, PGAPPNAME=name)))
        stack.callback(lambda: process.kill() if process.poll() is None else None)
        process.stdin.write(prefix + f"BEGIN ISOLATION LEVEL {isolation};\n" + sql + "\nSELECT 'ready';\n")
        process.stdin.flush()
        if process.stdout.readline().strip() != "ready":
            raise AssertionError(process.stderr.read())
        return process

    cases = [
        ("insert", "", insert(51, 7, 3), insert(52, 31, 5), "4.00|4.00"),
        ("update", insert(51, 7, 3) + insert(52, 31, 5), update(51, 1), update(52, 3), "2.00|2.00"),
        ("update-delete", insert(51, 7, 3) + insert(52, 31, 5), update(51, 1),
         f"DELETE FROM review WHERE review_id={uuid(52)};", "1.00|1.00"),
    ]
    if args.legacy:
        cases = cases[:1]

    for name, seed, a_sql, b_sql, expected in cases:
        levels = ["READ COMMITTED"] if args.legacy else ["READ COMMITTED", "REPEATABLE READ"]
        for isolation in levels:
            run("DELETE FROM review WHERE description='FOOD105 race';\n" + seed)
            with ExitStack() as stack:
                a = prepare_session(stack, "food105_A", "READ COMMITTED", a_sql)
                b = prepare_session(stack, "food105_B", isolation, "")
                b.stdin.write(b_sql + "\nCOMMIT;\n")
                b.stdin.flush()
                for _ in range(40):
                    waiting = run("SELECT wait_event_type FROM pg_stat_activity WHERE application_name='food105_B';")
                    if waiting == "Lock":
                        break
                    time.sleep(0.05)
                else:
                    raise AssertionError("B did not wait on a lock")
                _, a_error = a.communicate("COMMIT;\n", timeout=15)
                _, b_error = b.communicate(timeout=15)
                assert a.returncode == 0, a_error
                if isolation == "REPEATABLE READ":
                    assert b.returncode == 3 and "ERROR:  40001:" in b_error, b_error
                    after_rejection = run(observed)
                    stored, recomputed = after_rejection.split("|")
                    assert stored == recomputed, after_rejection
                    retry_isolation = run(
                        f"BEGIN ISOLATION LEVEL {isolation};\n"
                        "SHOW transaction_isolation;\n" + b_sql + "\nCOMMIT;"
                    )
                    assert retry_isolation == isolation.lower(), retry_isolation
                    outcome = "40001 and whole transaction retried at repeatable read"
                else:
                    assert b.returncode == 0, b_error
                    outcome = "both committed"
            actual = run(observed)
            if args.legacy:
                print(f"LEGACY|{name}|{isolation}|{outcome}|stored/recomputed={actual}", flush=True)
                assert actual == "5.00|4.00", actual
            else:
                assert actual == expected, (name, isolation, expected, actual)
                print(f"FOOD105|{name}|{isolation}|PASS|{outcome}|stored/recomputed={actual}", flush=True)
    run("DELETE FROM review WHERE description='FOOD105 race';")


if __name__ == "__main__":
    main()
