"""FOOD-106 benchmark and oracle launcher (psql and Git, Python standard library only)."""
import argparse
import json
import os
from pathlib import Path
import re
import statistics
import subprocess


BASELINE = "e625d4133328b18bc780a2457ff14fcf6ebb079f"
ROOT = Path(__file__).resolve().parents[1]
FILE = "db/schema/06_get_statistic.sql"

H1 = """SELECT c.courier_id,
    (SELECT count(*) FROM "order" o WHERE o.courier_id=c.courier_id AND o.status='доставлен') AS cnt,
    (SELECT coalesce(sum(commission),0) FROM "order" o
     WHERE o.courier_id=c.courier_id AND o.status='доставлен') AS commission_sum
FROM courier c"""
H2 = """SELECT c.courier_id, count(o.order_id) AS cnt, coalesce(sum(o.commission),0) AS commission_sum
FROM courier c LEFT JOIN "order" o ON o.courier_id=c.courier_id AND o.status='доставлен'
GROUP BY c.courier_id"""


def body(source):
    return source.split("AS $$", 1)[1].split("$$;", 1)[0].strip().rstrip(";")


def points(node):
    yield node
    for child in node.get("Plans", []):
        yield from points(child)


def summarize(samples):
    plan = samples[len(samples) // 2]["Plan"]
    nodes = list(points(plan))
    def scans(key, value):
        return [{k: n.get(k) for k in ("Node Type", "Actual Rows", "Actual Loops")}
                for n in nodes if n.get(key) == value]
    def times(key):
        values = [s[key] for s in samples]
        return {"median": statistics.median(values), "min": min(values), "max": max(values), "runs": values}
    return {
        "execution_ms": times("Execution Time"),
        "planning_ms": times("Planning Time"),
        "order": scans("Relation Name", "order"),
        "order_structure": scans("Relation Name", "order_structure"),
        "delivered": scans("CTE Name", "delivered"),
        "sorts": [{k: n.get(k) for k in ("Node Type", "Actual Rows", "Actual Loops", "Sort Key",
                                         "Sort Method", "Sort Space Used", "Sort Space Type")}
                  for n in nodes if "Sort" in n["Node Type"]],
        "aggregates": [{k: n.get(k) for k in ("Strategy", "Actual Rows", "Actual Loops", "Peak Memory Usage",
                                              "HashAgg Batches", "Disk Usage")}
                       for n in nodes if n["Node Type"] == "Aggregate"],
        "joins": [{k: n.get(k) for k in ("Node Type", "Actual Rows", "Actual Loops")}
                   for n in nodes if "Join" in n["Node Type"] or n["Node Type"] == "Nested Loop"],
        "subplans": [n.get("Subplan Name") for n in nodes if n.get("Parent Relationship") == "SubPlan"],
        "buffers": {k: plan.get(k, 0) for k in ("Shared Hit Blocks", "Shared Read Blocks",
                                                "Temp Read Blocks", "Temp Written Blocks")},
        "temp_blocks_max": {k: max(s["Plan"].get(k, 0) for s in samples)
                            for k in ("Temp Read Blocks", "Temp Written Blocks")},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--psql", default="psql")
    parser.add_argument("--dataset", action="append", default=[], help="SIZE:DB in the isolated cluster")
    parser.add_argument("--repeats", type=int, default=7)
    parser.add_argument("--timing-off", action="store_true", help="disable per-node timing, keep total execution time")
    parser.add_argument("--candidate-file", type=Path, action="append", default=[],
                        help="optional alternative SQL function for comparison")
    parser.add_argument("--compare-only", action="store_true", help="omit H.1/H.2 during prototype trials")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--verify", choices=["fixture", "generated", "lifecycle"])
    parser.add_argument("--database", help="isolated DB for --verify (or use PGDATABASE)")
    args = parser.parse_args()

    old_source = subprocess.check_output(["git", "show", f"{BASELINE}:{FILE}"], cwd=ROOT, encoding="utf-8")
    new_source = (ROOT / FILE).read_text(encoding="utf-8")
    env = dict(os.environ, PGCLIENTENCODING="UTF8")
    command = [args.psql, "-X", "-w", "-qAt", "-v", "ON_ERROR_STOP=1"]

    def psql(db, sql, extra=()):
        options = ["-d", db] if db else []
        return subprocess.run(command + options + list(extra), input=sql, text=True, encoding="utf-8",
                              capture_output=True, env=env, timeout=180)

    if args.verify:
        baseline_sql = old_source.replace("storozhev_food.get_statistic()", "pg_temp.get_statistic_baseline()", 1)
        options = []
        if args.verify != "fixture":
            options += ["-v", "generated=1"]
        if args.verify == "lifecycle":
            options += ["-v", "lifecycle=1"]
        result = psql(args.database, "CREATE TEMP TABLE init106(marker boolean);\n" + baseline_sql,
                      [*options, "-f", "-", "-f", str(ROOT / "db/food106_validation.sql")])
        print(result.stdout, end="")
        if result.stderr:
            print(result.stderr, end="")
        raise SystemExit(result.returncode)

    if not args.dataset or not args.output or args.repeats < 3:
        parser.error("benchmark needs --dataset and --output with at least three repetitions")

    new = body(new_source)
    queries = {
        "old": body(old_source),
        "new": new,
        "inline": new.replace("delivered AS MATERIALIZED", "delivered AS NOT MATERIALIZED", 1),
        "H1": H1,
        "H2": H2,
    }
    if args.compare_only:
        del queries["H1"], queries["H2"]
    for i, candidate in enumerate(args.candidate_file, start=1):
        queries[f"candidate{i}"] = body(candidate.read_text(encoding="utf-8"))
    timing = ", TIMING OFF" if args.timing_off else ""
    explain = f"EXPLAIN (ANALYZE, BUFFERS, VERBOSE, SETTINGS, FORMAT JSON{timing}) "
    results = {}
    for spec in args.dataset:
        size, db = spec.split(":", 1)
        session = [
            "SET search_path TO storozhev_food, pg_catalog;",
            "SET jit TO off; SET work_mem TO '4MB'; SET max_parallel_workers_per_gather TO 0;",
            "ANALYZE;",
            "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;",
            "SELECT setseed(0.106);",
            "SELECT 'F106:meta';",
            """SELECT json_build_object('version',version(),'work_mem',current_setting('work_mem'),
                'jit',current_setting('jit'),'parallel',current_setting('max_parallel_workers_per_gather'),
                'restaurants',(SELECT count(*) FROM restaurant),'orders',(SELECT count(*) FROM "order"),
                'delivered',(SELECT count(*) FROM "order" WHERE status='доставлен'),
                'positions',(SELECT count(*) FROM order_structure));""",
        ]
        names = list(queries)
        for iteration in range(-2, args.repeats):
            offset = (iteration + 2) % len(names)
            for variant in names[offset:] + names[:offset]:
                session += [f"SELECT 'F106:{variant}:{iteration}';", explain + queries[variant] + ";"]
        session += ["SELECT 'F106:H3:0';", explain + "SELECT * FROM get_statistic();", "COMMIT;"]
        result = psql(db, "\n".join(session), ["-f", "-"])
        if result.returncode:
            raise SystemExit(result.stderr)
        sections = re.split(r"^F106:(.+)$", result.stdout, flags=re.MULTILINE)
        entries = {sections[i]: json.loads(sections[i + 1]) for i in range(1, len(sections), 2)}
        raw = {name: [entries[f"{name}:{i}"][0] for i in range(args.repeats)] for name in names}
        raw["H3"] = [entries["H3:0"][0]]
        results[size] = {"settings": dict(entries["meta"], node_timing=not args.timing_off),
                         "summary": {k: summarize(v) for k, v in raw.items()}, "plans": raw}
        print(size, db, json.dumps({name: val["execution_ms"]["median"]
                                    for name, val in results[size]["summary"].items()}), flush=True)
    with args.output.open("w", encoding="utf-8") as file:
        json.dump(results, file, ensure_ascii=False, indent=2)


if __name__ == "__main__":
    main()
