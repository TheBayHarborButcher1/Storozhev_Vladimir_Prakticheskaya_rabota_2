"""Test FOOD-109 on two fresh, loopback-only PostgreSQL clusters with password HBA for inspector.

Deploy db/schema/01 through 08 (and the exts extension) in the indicated
food109_* databases. Do not deploy grants.sql before this script.
"""
import argparse
import os
from pathlib import Path
import re
import secrets
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--psql", default="psql")
    parser.add_argument("--new-port", type=int, required=True)
    parser.add_argument("--existing-port", type=int, required=True)
    parser.add_argument("--new-db", default="food109_new")
    parser.add_argument("--existing-db", default="food109_existing")
    parser.add_argument("--admin", default="food109_owner")
    args = parser.parse_args()
    if 5432 in (args.new_port, args.existing_port) or args.new_port == args.existing_port:
        raise SystemExit("Two distinct non-default test cluster ports are required.")
    if not all(re.fullmatch(r"food109_[a-z0-9_]+", name) for name in (args.new_db, args.existing_db)):
        raise SystemExit("Both databases must be dedicated food109_* test databases.")

    db_path = Path(__file__).resolve().parent
    grants = db_path / "schema" / "grants.sql"
    match = re.search(r"CREATE ROLE inspector LOGIN PASSWORD '([^']+)'", grants.read_text(encoding="utf-8"))
    if not match:
        raise SystemExit("Expected the assignment credential in grants.sql")
    assignment_password = match[1]
    fixture_password = secrets.token_urlsafe(24)
    env = dict(os.environ, PGCLIENTENCODING="UTF8", PGPASSFILE=os.devnull, PGCONNECT_TIMEOUT="5")
    env.pop("PGPASSWORD", None)
    env.pop("PGSERVICE", None)

    def psql(cluster, sql=None, files=(), extra=(), password=None, reject=False):
        port, database = cluster
        login = "inspector" if password is not None else args.admin
        environment = dict(env)
        if password is not None:
            environment["PGPASSWORD"] = password
        cmd = [args.psql, "-X", "-w", "-qAt", "-h", "127.0.0.1", "-p", str(port), "-d", database,
               "-U", login, "-v", "ON_ERROR_STOP=1", *extra]
        for file in files:
            cmd.extend(["-f", str(file)])
        result = subprocess.run(cmd, input=sql, text=True, encoding="utf-8", capture_output=True,
                                timeout=45, env=environment)
        if reject:
            if result.returncode != 2 or "password authentication failed" not in result.stderr:
                raise AssertionError("Expected a PostgreSQL password rejection")
        elif result.returncode:
            clean_error = result.stderr.replace(fixture_password, "<fixture password>").replace(
                assignment_password, "<assignment password>")
            raise RuntimeError(clean_error)
        return result.stdout.strip()

    new = args.new_port, args.new_db
    existing = args.existing_port, args.existing_db
    clusters = [new, existing]
    identifiers = [psql(cluster, "SELECT system_identifier FROM pg_control_system();") for cluster in clusters]
    if identifiers[0] == identifiers[1]:
        raise SystemExit("The two databases are in the same cluster.")
    for cluster in clusters:
        if psql(cluster, "SELECT count(*) FROM pg_roles WHERE rolname='inspector';") != "0":
            raise SystemExit("An inspector already exists. Use fresh test clusters.")
        hba = psql(cluster, """SELECT count(*) FROM pg_hba_file_rules
            WHERE error IS NULL AND auth_method='scram-sha-256' AND 'inspector'=ANY(user_name);""")
        if hba == "0":
            raise SystemExit("The cluster must require SCRAM for inspector.")
        psql(cluster, """CREATE SCHEMA food109_unrelated;
                         CREATE TABLE food109_unrelated.guard(dummy integer);
                         CREATE SEQUENCE storozhev_food.food109_test_seq;""")

    # All values below are synthetic and belong to the dedicated second cluster.
    psql(existing, f"""CREATE ROLE inspector LOGIN INHERIT CONNECTION LIMIT 4 VALID UNTIL '2040-01-01'
                         PASSWORD '{fixture_password}';
        CREATE ROLE food109_member NOLOGIN;
        GRANT food109_member TO inspector;
        ALTER ROLE inspector SET search_path TO pg_catalog;
        ALTER ROLE inspector SET statement_timeout TO '9s';
        ALTER ROLE inspector IN DATABASE {args.existing_db} SET application_name TO 'food109_fixture';""")

    def role_state(cluster):
        return psql(cluster, """SELECT jsonb_build_object(
            'attributes',to_jsonb(r)-'rolpassword','settings',(SELECT jsonb_agg(to_jsonb(s) ORDER BY s.setdatabase)
                FROM pg_db_role_setting s WHERE s.setrole=r.oid),
            'memberships',(SELECT jsonb_agg(to_jsonb(m) ORDER BY m.roleid,m.grantor)
                FROM pg_auth_members m WHERE m.member=r.oid)
            ) FROM pg_roles r WHERE rolname='inspector';""")

    identity = "SELECT session_user || '|' || current_user;"
    assert psql(existing, identity, password=fixture_password) == "inspector|inspector"
    print("AUTH|A01|PASS|fixture password before grants", flush=True)
    before = role_state(existing)
    for cluster in clusters:
        psql(cluster, files=[grants])
        first = role_state(cluster)
        psql(cluster, files=[grants])
        assert role_state(cluster) == first
    print("AUTH|A02|PASS|both grants runs in both clusters", flush=True)
    assert role_state(existing) == before
    print("AUTH|A03|PASS|existing OID, LOGIN, expiry, limits, flags, memberships and settings preserved", flush=True)
    assert psql(existing, identity, password=fixture_password) == "inspector|inspector"
    print("AUTH|A04|PASS|fixture password after grants", flush=True)
    psql(existing, identity, password=assignment_password, reject=True)
    print("AUTH|A05|PASS|assignment password rejected for existing role", flush=True)
    assert psql(new, identity, password=assignment_password) == "inspector|inspector"
    print("AUTH|A06|PASS|assignment password accepted for newly created role", flush=True)
    psql(new, identity, password=fixture_password, reject=True)
    print("AUTH|A07|PASS|control password rejected for newly created role", flush=True)

    least_rights = """SELECT NOT (rolsuper OR rolcreaterole OR rolcreatedb OR rolreplication OR rolbypassrls)
             AND NOT has_schema_privilege('food109_unrelated','USAGE')
             AND NOT has_table_privilege((
                 SELECT c.oid FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
                 WHERE n.nspname='food109_unrelated' AND c.relname='guard'
             ),'SELECT')
             AND has_sequence_privilege('storozhev_food.food109_test_seq','USAGE')
             AND nextval('storozhev_food.food109_test_seq')=1
    FROM pg_roles WHERE rolname=current_user;"""
    for cluster, password in [(new, assignment_password), (existing, fixture_password)]:
        assert psql(cluster, least_rights, password=password) == "t"
    print("AUTH|A08|PASS|sequence works and unrelated/admin rights are absent in both clusters", flush=True)
    script = db_path / "food109_validation.sql"
    for label, cluster, password in [("new", new, assignment_password), ("existing", existing, fixture_password)]:
        print("BEGIN|authenticated|" + label, flush=True)
        print(psql(cluster, files=[script], password=password), flush=True)
    print("BEGIN|set-role|new", flush=True)
    print(psql(new, files=[script], extra=["-v", "set_role=1"]), flush=True)


if __name__ == "__main__":
    main()
