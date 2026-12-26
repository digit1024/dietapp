"""P6c close-out adversarial replay — destructive account-delete path + fix-round spot items.

Everything here builds fixtures through the HTTP API (admin create stamps the
real approved_by / approved_at; custom food + templates go through POST /foods,
POST /templates, POST /admin/templates) — the delete-target users are NOT made
by `manage_users.py create`. The deletion itself is replayed through the real
operator CLI (`cli.main([...])` -> app.users.delete_user), i.e. the shipped path.

Covers the close-out brief items 2(a)-(f) and 5. Run against the scratch
`..._test` database the harness provisions; the suite truncates per test so each
scenario starts with only the bootstrapped admin.
"""

import importlib.util
import pathlib
import sys
import threading
import time
from datetime import date, timedelta

import psycopg
import pytest
from psycopg import sql as pg_sql
from psycopg.rows import dict_row
from conftest import (
    ADMIN_USER,
    DB_SCHEMA,
    DEFAULT_USER_PASSWORD,
    create_user,
    login_headers,
    sync_conn,
)

from app import users as users_mod

PW = "p6c-verify-pass-1"  # > MIN_PASSWORD_LENGTH, env-independent fixture creds

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "manage_users.py"


def _load_cli():
    spec = importlib.util.spec_from_file_location("manage_users_adv", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    sys.modules["manage_users_adv"] = module
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def cli():
    yield _load_cli()
    sys.modules.pop("manage_users_adv", None)


@pytest.fixture
def feed_password(monkeypatch):
    def _feed(*answers: str):
        it = iter(answers)
        monkeypatch.setattr("getpass.getpass", lambda prompt="": next(it))
    return _feed


@pytest.fixture
def hist(client):
    """Composer account (own API-shaped diary), mirroring the fusion suite."""
    create_user("p6c_histuser", DEFAULT_USER_PASSWORD)
    headers = login_headers(client, "p6c_histuser", DEFAULT_USER_PASSWORD)
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = 'p6c_histuser'").fetchone()["id"]
    return {"headers": headers, "uid": uid}


def _recent_day(offset: int) -> str:
    """A date inside the 30-day recall window (today - offset days)."""
    return (date.today() - timedelta(days=offset)).isoformat()


# ---------------------------------------------------------------- helpers ----
def _api_new_user(client, admin_headers, username, role="user"):
    """Create via POST /admin/users (production path: approved_by = actor,
    approved_at = now() because admin creates land active)."""
    r = client.post(
        "/api/v1/admin/users",
        headers=admin_headers,
        json={"username": username, "password": PW, "role": role},
    )
    assert r.status_code == 201, r.text
    return r.json()


def _uid(username):
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT id FROM users WHERE username = %s", (username,)
        ).fetchone()
    return row["id"]


def _api_custom_food(client, headers, name="p6c special kefir", calories=55.0):
    r = client.post(
        "/api/v1/foods", headers=headers,
        json={"name": name, "calories": calories, "protein": 3.0},
    )
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _api_template(client, headers, food_id, name, *, admin=False):
    path = "/api/v1/admin/templates" if admin else "/api/v1/templates"
    r = client.post(
        path, headers=headers,
        json={"name": name, "servings": 1,
              "ingredients": [{"food_id": food_id, "grams": 100}]},
    )
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _audit_rows(action):
    with sync_conn() as conn:
        return conn.execute(
            "SELECT * FROM admin_audit_log WHERE action = %s ORDER BY id",
            (action,)).fetchall()


def _tpl_line_count(tpl_id):
    with sync_conn() as conn:
        return conn.execute(
            "SELECT count(*) AS n FROM template_items WHERE template_id = %s",
            (tpl_id,)).fetchone()["n"]


# ===================================================== 2(a): approver delete ===
def test_a_admin_approver_delete_nulls_refs_keeps_timestamps(client, cli, capsys):
    # bootstrap admin promotes a second admin so the delete is legal at all
    admin_headers = login_headers(client, ADMIN_USER, "test-admin-pass")
    _api_new_user(client, admin_headers, "delappr", role="admin")
    appr_headers = login_headers(client, "delappr", PW)

    # delappr approves three accounts THROUGH THE API (approved_by = delappr)
    approved_ids = [_api_new_user(client, appr_headers, f"appr_{i}")["id"]
                    for i in range(3)]
    with sync_conn() as conn:  # production stamp must really be set
        for aid in approved_ids:
            row = conn.execute(
                "SELECT approved_by, approved_at FROM users WHERE id = %s",
                (aid,)).fetchone()
            assert row["approved_by"] == _uid("delappr")
            assert row["approved_at"] is not None

    assert cli.main(["delete", "delappr", "--yes"]) == 0
    out = capsys.readouterr().out
    assert "deleted account delappr" in out
    assert "approval refs cleared: 3" in out

    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE username='delappr'") \
            .fetchone() is None
        for aid in approved_ids:
            row = conn.execute(
                "SELECT approved_by, approved_at FROM users WHERE id = %s",
                (aid,)).fetchone()
            assert row["approved_by"] is None, "approval ref not cleared"
            assert row["approved_at"] is not None, "approval timestamp must survive"

    audits = _audit_rows("user.delete")
    assert audits, "no user.delete audit"
    assert "approvals_cleared=3" in audits[-1]["detail"], audits[-1]["detail"]
    assert audits[-1]["target_user_id"] is None  # trail detaches from the account


# ================================== 2(b): foreign/global template line ===
def test_b_refusal_names_template_then_force_detach(client, cli, capsys):
    admin_headers = login_headers(client, ADMIN_USER, "test-admin-pass")
    _api_new_user(client, admin_headers, "delvictim", role="admin")
    v = login_headers(client, "delvictim", PW)

    food = _api_custom_food(client, v)
    private_tpl = _api_template(client, v, food, "victim own bowl")      # own line -> cascade
    global_tpl = _api_template(client, v, food, "Shared house bowl",
                               admin=True)                               # global -> BLOCKING

    # ---- refusal: --yes WITHOUT --force-detach ----
    assert cli.main(["delete", "delvictim", "--yes"]) == 1
    err = capsys.readouterr().err
    assert "Traceback" not in err
    assert f"#{global_tpl}" in err, f"refusal must name the blocking template id: {err}"
    assert "--force-detach" in err
    # FULL ROLLBACK: account, product and BOTH lines survive
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE username='delvictim'") \
            .fetchone() is not None
        assert conn.execute("SELECT 1 FROM foods WHERE id=%s", (food,)) \
            .fetchone() is not None
    assert _tpl_line_count(private_tpl) == 1 and _tpl_line_count(global_tpl) == 1
    assert not _audit_rows("user.delete"), "refusal must not write any audit"

    # ---- accepted: --yes --force-detach ----
    assert cli.main(["delete", "delvictim", "--yes", "--force-detach"]) == 0
    out = capsys.readouterr().out
    assert "Traceback" not in out
    assert "detached 1 foreign shared-template line" in out
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE username='delvictim'") \
            .fetchone() is None
        assert conn.execute("SELECT 1 FROM foods WHERE id=%s", (food,)) \
            .fetchone() is None
        # private template rode the owner cascade (row gone)
        assert conn.execute("SELECT 1 FROM templates WHERE id=%s", (private_tpl,)) \
            .fetchone() is None
        # global template SURVIVES but its blocking line was the only thing dropped
        assert conn.execute("SELECT 1 FROM templates WHERE id=%s", (global_tpl,)) \
            .fetchone() is not None
        assert _tpl_line_count(global_tpl) == 0
    audits = _audit_rows("user.delete")
    assert "detached_lines=1" in audits[-1]["detail"], audits[-1]["detail"]


# ============================================ 2(c): last/suspended admin semantics
def test_c1_last_active_admin_refused(client, cli, capsys):
    assert cli.main(["delete", ADMIN_USER, "--yes"]) == 1
    err = capsys.readouterr().err
    assert "last ACTIVE admin" in err and "Traceback" not in err
    assert _uid(ADMIN_USER) is not None


def test_c2_suspended_last_admin_distinct_message(client, cli, capsys):
    assert cli.main(["suspend", ADMIN_USER, "--reason", "drill"]) == 0
    assert cli.main(["delete", ADMIN_USER, "--yes"]) == 1
    err = capsys.readouterr().err
    assert "NO active admin exists or would remain" in err
    assert "last ACTIVE admin" not in err   # the distinct sentence
    assert "Traceback" not in err
    assert _uid(ADMIN_USER) is not None


def test_c3_second_active_admin_makes_delete_allowed(client, cli, capsys):
    admin_headers = login_headers(client, ADMIN_USER, "test-admin-pass")
    _api_new_user(client, admin_headers, "admin2", role="admin")
    _api_new_user(client, admin_headers, "admin3", role="admin")
    assert cli.main(["delete", "admin2", "--yes"]) == 0
    capsys.readouterr()
    # an admin whose target is SUSPENDED still deletes when another ACTIVE
    # admin exists -> refusal is keyed on other_active_admins, not target status
    assert cli.main(["suspend", "admin3", "--reason", "off"]) == 0
    capsys.readouterr()
    assert cli.main(["delete", "admin3", "--yes"]) == 0
    with sync_conn() as conn:
        n_active = conn.execute(
            "SELECT count(*) AS n FROM users WHERE role='admin' AND status='active'"
        ).fetchone()["n"]
        assert n_active == 1  # only the bootstrap admin remains active


# ===================================================== 2(d): failures are clean ===
def test_d_every_failure_rc1_no_traceback(client, cli, capsys, monkeypatch):
    # (i) unknown user
    assert cli.main(["delete", "no-such-account", "--yes"]) == 1
    e = capsys.readouterr().err
    assert "no user named" in e and "Traceback" not in e
    # (ii) refusal without force-detach
    admin_headers = login_headers(client, ADMIN_USER, "test-admin-pass")
    _api_new_user(client, admin_headers, "delrefuser", role="admin")
    v = login_headers(client, "delrefuser", PW)
    food = _api_custom_food(client, v)
    _api_template(client, v, food, "Global blocker", admin=True)
    assert cli.main(["delete", "delrefuser", "--yes"]) == 1
    assert "Traceback" not in capsys.readouterr().err
    # (iii) raw psycopg failure surfacing (BL-3 arm)
    async def _boom(*a, **k):
        raise psycopg.errors.ForeignKeyViolation("update or delete violates FK")
    monkeypatch.setattr(users_mod, "delete_user", _boom)
    assert cli.main(["delete", ADMIN_USER, "--yes"]) == 1
    err = capsys.readouterr().err
    assert err.startswith("error: database failure")
    assert "23503" in err and "Traceback" not in err


# ============================================ 2(e): dry-run zero writes + ordering
def test_e_dry_run_zero_writes_and_checks_before_mutation(client, cli, capsys):
    admin_headers = login_headers(client, ADMIN_USER, "test-admin-pass")
    _api_new_user(client, admin_headers, "deldry", role="admin")
    v = login_headers(client, "deldry", PW)
    food = _api_custom_food(client, v)
    _api_template(client, v, food, "dry bowl")  # owned line rides the cascade fingerprint

    def fingerprint():
        with sync_conn() as conn:
            def scalar(sql, *p):
                return conn.execute(sql, p).fetchone()
            return {
                "users": scalar("SELECT count(*), coalesce(sum(id),0) FROM users")["count"],
                "foods": scalar("SELECT count(*) AS c, coalesce(sum(id),0) AS s FROM foods"),
                "tpl_items": scalar(
                    "SELECT count(*) AS c, coalesce(sum(id),0) AS s FROM template_items"),
                "audit_delete": len(_audit_rows("user.delete")),
            }

    before = fingerprint()

    # ---- dry-run: reports, writes nothing ----
    assert cli.main(["delete", "deldry", "--dry-run"]) == 0
    out = capsys.readouterr().out
    assert "would delete account deldry" in out and "NO CHANGES MADE" in out
    assert fingerprint() == before, "dry-run mutated data or wrote audit"

    # ---- no FOR UPDATE residue: a fresh lock grab succeeds immediately ----
    with sync_conn() as conn:  # autocommit; explicit txn for the row lock
        conn.execute("BEGIN")
        try:
            conn.execute("SET LOCAL lock_timeout = '2s'")
            conn.execute("SELECT id FROM users WHERE username='deldry' FOR UPDATE NOWAIT")
        finally:
            conn.execute("ROLLBACK")

    # ---- the guard/FK scans run BEFORE any mutation: hold the target row and
    #      show the real delete stalls at its own SELECT ... FOR UPDATE with the
    #      account, product and line all still present and no audit written. ----
    uid = _uid("deldry")
    holder = psycopg.connect(
        "postgresql://" + _dsn_userinfo() + f"@localhost:5433/{_dbname()}",
        autocommit=False, row_factory=dict_row)
    holder.execute(pg_sql.SQL("SET search_path TO {}, public").format(
        pg_sql.Identifier(DB_SCHEMA)))
    holder.execute("SELECT id FROM users WHERE id = %s FOR UPDATE", (uid,))

    result = {}

    def _run_delete():
        result["rc"] = cli.main(["delete", "deldry", "--yes"])

    th = threading.Thread(target=_run_delete)
    th.start()
    try:
        # poll until the delete connection is blocked on a row lock, or fail
        blocked = False
        for _ in range(80):
            time.sleep(0.05)
            with sync_conn() as c:
                row = c.execute(
                    "SELECT pid FROM pg_stat_activity"
                    " WHERE state = 'active' AND wait_event_type = 'Lock'"
                    "   AND query ILIKE '%%FROM users WHERE%%FOR UPDATE%%'").fetchone()
            if row:
                blocked = True
                break
        assert blocked, "delete never reached the FOR UPDATE wait (unexpected order)"
        # while blocked: nothing has been destroyed yet
        with sync_conn() as c:
            assert c.execute("SELECT 1 FROM users WHERE id=%s", (uid,)).fetchone()
            assert c.execute("SELECT 1 FROM foods WHERE id=%s", (food,)).fetchone()
        assert len(_audit_rows("user.delete")) == before["audit_delete"]

        holder.rollback()  # release the row lock
        th.join(timeout=15)
        assert not th.is_alive(), "delete did not resume after lock release"
        assert result.get("rc") == 0
        with sync_conn() as c:
            assert c.execute("SELECT 1 FROM users WHERE id=%s", (uid,)).fetchone() is None
        assert _audit_rows("user.delete")  # now the audit exists
    finally:
        if not holder.closed:
            holder.close()
        if th.is_alive():
            th.join(timeout=15)


def _dsn_userinfo():
    # reuse the harness credentials without ever printing them. Read them from
    # DATABASE_URL (conftest pins it): CI exports no POSTGRES_USER at job scope,
    # it only lives inside the postgres service container.
    import os
    from urllib.parse import urlsplit
    parts = urlsplit(os.environ["DATABASE_URL"])
    return f"{parts.username}:{parts.password}"


def _dbname():
    import os
    from urllib.parse import urlsplit
    return urlsplit(os.environ["DATABASE_URL"]).path.lstrip("/")


# ===================================================== 2(f): meal SET NULL ===
def test_f_custom_food_in_other_users_meal_items(client, cli, capsys):
    admin_headers = login_headers(client, ADMIN_USER, "test-admin-pass")
    _api_new_user(client, admin_headers, "delmealf", role="user")
    _api_new_user(client, admin_headers, "mealfobs", role="user")
    owner = login_headers(client, "delmealf", PW)   # owner (not needed beyond create)
    obs = login_headers(client, "mealfobs", PW)
    food = _api_custom_food(client, owner, name="observer borrows this")

    # observer logs a real MEAL through the API, then attaches the owner's
    # stamped product as a line. The API forbids cross-user private-food
    # references by design, so the food_id rides onto an API-created item via
    # SQL — the row is exactly the shape the meal path would write.
    r = client.post("/api/v1/meals", headers=obs, json={
        "date": "2024-06-01", "time": "13:00", "name": "Borrowed bowl",
        "items": [{"label": "side", "grams": 10, "unit": "g", "calories": 10}],
    })
    assert r.status_code == 201, r.text
    meal_id = r.json()["id"]
    with sync_conn() as conn:
        conn.execute(
            "INSERT INTO meal_items (meal_id, position, food_id, label, grams,"
            " unit, macro_snapshot) VALUES (%s, 1, %s, 'Borrowed special',"
            " 120, 'g', '{\"calories\": 5500}'::jsonb)", (meal_id, food))
        before = conn.execute(
            "SELECT food_id, label, macro_snapshot FROM meal_items"
            " WHERE meal_id = %s AND position = 1", (meal_id,)).fetchone()
    assert before["food_id"] == food

    assert cli.main(["delete", "delmealf", "--yes"]) == 0
    capsys.readouterr()
    with sync_conn() as conn:
        after = conn.execute(
            "SELECT food_id, label, macro_snapshot FROM meal_items"
            " WHERE meal_id = %s AND position = 1", (meal_id,)).fetchone()
        assert after["food_id"] is None, "expected SET NULL"
        assert after["label"] == before["label"]
        assert after["macro_snapshot"] == before["macro_snapshot"]  # history intact
        assert conn.execute("SELECT 1 FROM meals WHERE id=%s", (meal_id,)).fetchone()
        assert conn.execute("SELECT 1 FROM foods WHERE id=%s", (food,)).fetchone() is None


# ===================================================== 5: history parity ===
def test_5_open_vs_fusion_caps_and_shape_parity(client, hist):
    headers = hist["headers"]

    # 14 distinct meal_names + 14 distinct item signatures, all within the
    # 30-day recall window (today-relative) and all matching the token "parity"
    for i in range(14):
        r = client.post("/api/v1/meals", headers=headers, json={
            "date": _recent_day(i + 1), "time": "12:00", "name": f"parity meal {i:02d}",
            "items": [{"label": f"parity item {i:02d}", "grams": 100 + i,
                        "unit": "g", "calories": 50}],
        })
        assert r.status_code == 201, r.text

    # 6 templates -> both surfaces cap the templates section at 5
    food = _api_custom_food(client, headers)
    for i in range(6):
        _api_template(client, headers, food, f"parity tpl {i:02d}")

    open_body = client.get("/api/v1/foods/history", headers=headers).json()
    fusion = client.get(
        "/api/v1/foods/search?q=parity&includeHistory=true", headers=headers
    ).json()
    fus_body = fusion["history"]

    # same SHAPES on both surfaces
    assert set(open_body) == {"recent_items", "past_meals", "templates"}
    assert set(fus_body) == set(open_body)
    assert set(open_body["recent_items"][0]) >= {
        "label", "unit", "grams", "uses", "snapshot"}
    assert set(open_body["past_meals"][0]) >= {
        "meal_id", "name", "uses", "item_count", "totals"}
    assert set(open_body["templates"][0]) >= {
        "id", "name", "servings", "is_global", "totals", "item_count", "updated_at"}

    # the documented cap split: open 12 / fusion 10 (identical data)
    assert len(open_body["recent_items"]) == 12, len(open_body["recent_items"])
    assert len(fus_body["recent_items"]) == 10, len(fus_body["recent_items"])
    assert len(open_body["past_meals"]) == 5
    assert len(fus_body["past_meals"]) == 5
    assert len(open_body["templates"]) == 5
    assert len(fus_body["templates"]) == 5
