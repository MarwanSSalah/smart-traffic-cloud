"""Database layer.

- In AWS: MySQL on Amazon RDS (DB_HOST is set). The password comes from
  AWS Secrets Manager, injected by ECS as an env var. Nothing is hardcoded.
- Locally / in CI tests: SQLite (DB_HOST not set).

All queries are parameterized (protects against SQL injection).
"""
import os
import sqlite3
import threading

FINES_EGP = {"SPEEDING": 500, "RED_LIGHT": 1000, "BUS_LANE": 300, "NO_SEATBELT": 200}

_local = threading.local()


def _is_mysql():
    return bool(os.getenv("DB_HOST"))


def _connect():
    if _is_mysql():
        import pymysql
        return pymysql.connect(
            host=os.environ["DB_HOST"],
            port=int(os.getenv("DB_PORT", "3306")),
            user=os.getenv("DB_USER", "admin"),
            password=os.environ["DB_PASSWORD"],
            database=os.getenv("DB_NAME", "traffic"),
            autocommit=True,
            connect_timeout=5,
            cursorclass=pymysql.cursors.DictCursor,
        )
    path = os.getenv("SQLITE_PATH", "/tmp/traffic.db")
    conn = sqlite3.connect(path, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    return conn


def get_conn():
    conn = getattr(_local, "conn", None)
    if conn is None:
        conn = _connect()
        _local.conn = conn
    elif _is_mysql():
        conn.ping(reconnect=True)
    return conn


def reset_conn():
    conn = getattr(_local, "conn", None)
    if conn is not None:
        try:
            conn.close()
        except Exception:
            pass
    _local.conn = None


def _sql(q):
    # MySQL uses %s, SQLite uses ?
    return q if _is_mysql() else q.replace("%s", "?")


def query(q, params=()):
    conn = get_conn()
    cur = conn.cursor()
    cur.execute(_sql(q), params)
    rows = cur.fetchall()
    return [dict(r) for r in rows]


def execute(q, params=()):
    conn = get_conn()
    cur = conn.cursor()
    cur.execute(_sql(q), params)
    if not _is_mysql():
        conn.commit()
    return cur.rowcount


def init_sqlite():
    """Create tables + seed data for local runs and CI tests."""
    if _is_mysql():
        return
    here = os.path.dirname(os.path.abspath(__file__))
    schema_file = os.path.join(here, "schema_sqlite.sql")
    conn = get_conn()
    with open(schema_file) as f:
        conn.executescript(f.read())
    conn.commit()


def find_vehicle(plate):
    rows = query("SELECT plate, owner_name, owner_email, owner_phone, model "
                 "FROM vehicles WHERE plate = %s", (plate,))
    return rows[0] if rows else None


def insert_violation(v):
    execute(
        "INSERT INTO violations (id, camera_id, intersection, plate, vtype, speed, "
        "speed_limit, evidence_key, received_at, encrypted) "
        "VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)",
        (v["id"], v["camera_id"], v["intersection"], v["plate"], v["type"],
         v.get("speed"), v.get("speed_limit"), v.get("evidence_key"),
         v["received_at"], 1 if v.get("encrypted") else 0),
    )


def insert_ticket(t):
    execute(
        "INSERT INTO tickets (id, violation_id, plate, owner_name, fine_egp, status, "
        "issued_at, processed_by) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)",
        (t["id"], t["violation_id"], t["plate"], t.get("owner_name"), t["fine_egp"],
         t["status"], t["issued_at"], t["processed_by"]),
    )


def ticket_exists(violation_id):
    return bool(query("SELECT id FROM tickets WHERE violation_id = %s", (violation_id,)))


def list_tickets(limit=50):
    return query(
        "SELECT t.id, t.violation_id, t.plate, t.owner_name, t.fine_egp, t.status, "
        "t.issued_at, t.processed_by, v.vtype, v.intersection, v.camera_id, v.speed, "
        "v.speed_limit, v.evidence_key, v.encrypted "
        "FROM tickets t JOIN violations v ON v.id = t.violation_id "
        "ORDER BY t.issued_at DESC LIMIT %s", (int(limit),))


def get_violation(vid):
    rows = query("SELECT * FROM violations WHERE id = %s", (vid,))
    return rows[0] if rows else None


def stats():
    def one(q):
        r = query(q)
        return list(r[0].values())[0] if r else 0
    by_type = query("SELECT vtype, COUNT(*) AS n FROM violations GROUP BY vtype")
    by_status = query("SELECT status, COUNT(*) AS n FROM tickets GROUP BY status")
    return {
        "violations": int(one("SELECT COUNT(*) AS n FROM violations") or 0),
        "tickets": int(one("SELECT COUNT(*) AS n FROM tickets") or 0),
        "fines_total_egp": int(one("SELECT COALESCE(SUM(fine_egp),0) AS n FROM tickets "
                                   "WHERE status = 'ISSUED'") or 0),
        "vehicles_registered": int(one("SELECT COUNT(*) AS n FROM vehicles") or 0),
        "by_type": {r["vtype"]: int(r["n"]) for r in by_type},
        "by_status": {r["status"]: int(r["n"]) for r in by_status},
    }
