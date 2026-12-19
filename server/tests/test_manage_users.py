"""scripts/manage_users.py — the operator CLI.

Tested through main() end to end (arg parsing, connection, search_path, the
reused users-domain functions, audit rows, error mapping). Passwords are fed
by monkeypatching getpass, exactly as an operator would type them — the CLI
deliberately has no --password flag.
"""

import importlib.util
import pathlib
import subprocess
import sys

import pytest
from conftest import ADMIN_USER, TEST_DATABASE_URL, login_headers, sync_conn

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "manage_users.py"


def _load_cli():
    spec = importlib.util.spec_from_file_location("manage_users", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    sys.modules["manage_users"] = module
    spec.loader.exec_module(module)
    return module


@pytest.fixture
def cli():
    yield _load_cli()
    sys.modules.pop("manage_users", None)


@pytest.fixture
def feed_password(monkeypatch):
    """Replace the hidden prompt with a queue of canned answers."""

    def _feed(*answers: str):
        it = iter(answers)
        monkeypatch.setattr("getpass.getpass", lambda prompt="": next(it))

    return _feed


def _audit_rows(action: str):
    with sync_conn() as conn:
        return conn.execute(
            "SELECT * FROM admin_audit_log WHERE action = %s ORDER BY id", (action,)
        ).fetchall()


def test_help_lists_every_command(cli, capsys):
    with pytest.raises(SystemExit) as exc:
        cli.main(["--help"])
    assert exc.value.code == 0
    out = capsys.readouterr().out
    for cmd in ("create", "list", "approve", "suspend", "reactivate",
                "set-role", "set-quota", "reset-password", "delete"):
        assert cmd in out


def test_missing_subcommand_is_a_usage_error(cli):
    with pytest.raises(SystemExit) as exc:
        cli.main([])
    assert exc.value.code == 2


def test_create_and_list(client, cli, feed_password, capsys):
    feed_password("cli-pass-123", "cli-pass-123")
    assert cli.main(["create", "cliuser", "--email", "cli@example.com"]) == 0
    out = capsys.readouterr().out
    assert "created user cliuser" in out

    # The account really works through the API.
    login_headers(client, "cliuser", "cli-pass-123")

    assert cli.main(["list"]) == 0
    listing = capsys.readouterr().out
    assert "cliuser" in listing and ADMIN_USER in listing
    assert "cli@example.com" in listing

    # create_user through the CLI writes an audit row with a NULL actor.
    rows = _audit_rows("user.create")
    assert len(rows) == 1
    assert rows[0]["actor_user_id"] is None
    assert "cliuser" in rows[0]["detail"]


def test_create_password_mismatch(client, cli, feed_password, capsys):
    feed_password("cli-pass-123", "different-456")
    assert cli.main(["create", "mismatch"]) == 1
    assert "do not match" in capsys.readouterr().err
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT 1 FROM users WHERE username = 'mismatch'"
        ).fetchone() is None


def test_create_rejects_weak_password(client, cli, feed_password, capsys):
    feed_password("short", "short")
    assert cli.main(["create", "weakling"]) == 1
    assert "at least" in capsys.readouterr().err


def test_create_duplicate_username(client, cli, feed_password, capsys):
    feed_password("cli-pass-123", "cli-pass-123")
    assert cli.main(["create", "dupe"]) == 0
    capsys.readouterr()
    feed_password("cli-pass-456", "cli-pass-456")
    assert cli.main(["create", "dupe"]) == 1
    assert "already exists" in capsys.readouterr().err


def test_suspend_reactivate_cycle(client, cli, capsys):
    from conftest import create_user

    create_user("clisue", "clisue-pass-12")
    headers = login_headers(client, "clisue", "clisue-pass-12")

    assert cli.main(["suspend", "clisue", "--reason", "cli abuse"]) == 0
    assert "suspended clisue" in capsys.readouterr().out
    # Suspension kills the live API token immediately.
    assert client.get("/api/v1/meals", headers=headers).status_code == 401
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT suspension_reason FROM users WHERE username = 'clisue'"
        ).fetchone()
    assert row["suspension_reason"] == "cli abuse"

    assert cli.main(["reactivate", "clisue"]) == 0
    assert client.get("/api/v1/meals", headers=headers).status_code == 200

    rows = _audit_rows("user.suspend") + _audit_rows("user.reactivate")
    assert len(rows) == 2
    assert all(r["actor_user_id"] is None for r in rows)


def test_suspend_requires_reason(cli):
    with pytest.raises(SystemExit) as exc:
        cli.main(["suspend", "whoever"])
    assert exc.value.code == 2


def test_approve_pending(client, cli, capsys):
    from conftest import create_user

    create_user("clipenny", "clipenny-pass", status="pending")
    assert client.post(
        "/api/v1/login", json={"username": "clipenny", "password": "clipenny-pass"}
    ).status_code == 403
    assert cli.main(["approve", "clipenny"]) == 0
    assert "approved clipenny" in capsys.readouterr().out
    login_headers(client, "clipenny", "clipenny-pass")


def test_set_role_and_quota(client, cli, capsys):
    from conftest import create_user

    create_user("climb", "climb-pass-123")
    assert cli.main(["set-role", "climb", "admin"]) == 0
    headers = login_headers(client, "climb", "climb-pass-123")
    assert client.get("/api/v1/admin/users", headers=headers).status_code == 200

    assert cli.main(["set-quota", "climb", "12"]) == 0
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT max_private_recipes FROM users WHERE username = 'climb'"
        ).fetchone()
    assert row["max_private_recipes"] == 12

    assert cli.main(["set-quota", "climb", "--default"]) == 0
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT max_private_recipes FROM users WHERE username = 'climb'"
        ).fetchone()
    assert row["max_private_recipes"] is None


def test_reset_password(client, cli, feed_password, capsys):
    from conftest import create_user

    create_user("cliforget", "cliforget-pass1")
    feed_password("brand-new-pass1", "brand-new-pass1")
    assert cli.main(["reset-password", "cliforget"]) == 0
    assert "password reset" in capsys.readouterr().out
    assert client.post(
        "/api/v1/login", json={"username": "cliforget", "password": "cliforget-pass1"}
    ).status_code == 401
    login_headers(client, "cliforget", "brand-new-pass1")
    rows = _audit_rows("user.reset_password")
    assert len(rows) == 1 and rows[0]["detail"] is None


def test_unknown_user_is_a_clean_error(cli, capsys):
    assert cli.main(["approve", "nobody-here"]) == 1
    err = capsys.readouterr().err
    assert "no user named" in err


def test_database_url_override_is_honoured(client, cli, capsys):
    # Same DB through an explicit DSN — proves the flag path and that the
    # script never invents its own connection settings.
    assert cli.main(["--database-url", TEST_DATABASE_URL, "list"]) == 0
    assert ADMIN_USER in capsys.readouterr().out


def test_invalid_schema_override_is_rejected_cleanly(cli, capsys):
    """--schema must go through Settings' SQL_IDENTIFIER_RE validator; a copy
    that skips it would let a hostile value reach alembic/env.py's unquoted
    libpq options string. The failure has to be a clean CLI error, never a
    traceback."""
    for bad in ("bad-schema", "x; DROP TABLE users", "has space", "1leading"):
        assert cli.main(["--schema", bad, "list"]) == 1
        err = capsys.readouterr().err
        assert "invalid db_schema" in err, (bad, err)
        assert "Traceback" not in err


def test_script_help_runs_standalone_without_a_database():
    # `--help` must work in a bare shell (argparse exits before connecting).
    proc = subprocess.run(
        [sys.executable, str(SCRIPT), "--help"], capture_output=True, text=True
    )
    assert proc.returncode == 0
    assert "manage_users" in proc.stdout


# ------------------------------------------------------------------ delete ---


def _uid(username):
    with sync_conn() as conn:
        return conn.execute("SELECT id FROM users WHERE username = %s",
                            (username,)).fetchone()["id"]


def _seed_owned_data(username):
    """Direct-SQL seed of everything an account can own: diary (+items),
    template (+line), PAT, custom product, profile row."""
    uid = _uid(username)
    with sync_conn() as conn:
        meal = conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity,"
            " unit, calories, created_at) VALUES (%s, '2026-12-01', '12:00',"
            " 'Del meal', 1, 'g', 100, now()) RETURNING id",
            (uid,)).fetchone()["id"]
        conn.execute(
            "INSERT INTO meal_items (meal_id, position, label, grams, unit,"
            " macro_snapshot) VALUES (%s, 0, 'Del line', 100, 'g',"
            " '{\"calories\": 100}'::jsonb)", (meal,))
        custom = conn.execute(
            "INSERT INTO foods (source, source_id, calories, origin_data)"
            " VALUES ('custom', %s, 500, %s::jsonb) RETURNING id",
            (f"del-{uid}", f'{{"created_by": {uid}, "data_type": "Custom"}}')
        ).fetchone()["id"]
        tpl = conn.execute(
            "INSERT INTO templates (owner_id, name, servings, created_at,"
            " updated_at) VALUES (%s, 'Del bowl', 1, now(), now())"
            " RETURNING id", (uid,)).fetchone()["id"]
        conn.execute(
            "INSERT INTO template_items (template_id, position, food_id, grams)"
            " VALUES (%s, 0, %s, 50)", (tpl, custom))
        conn.execute(
            "INSERT INTO personal_access_tokens (user_id, name, token_prefix,"
            " token_hash) VALUES (%s, 'laptop', 'pat_x',"
            " 'hash-del-' || %s)", (uid, uid))
        conn.execute(
            "INSERT INTO user_profile (user_id, sex, birth_year, height_cm,"
            " weight_kg, activity_level, goal_type, plan_mode, diet_style)"
            " VALUES (%s, 'male', 1990, 180, 80, 'moderate', 'maintain',"
            " 'maintain', 'balanced')", (uid,))
    return uid


def _owned_counts(uid):
    with sync_conn() as conn:
        out = {}
        for label, sql in (
            ("meals", "SELECT count(*) AS n FROM meals WHERE user_id = %s"),
            ("items", "SELECT count(*) AS n FROM meal_items i JOIN meals m"
                      " ON m.id = i.meal_id WHERE m.user_id = %s"),
            ("templates", "SELECT count(*) AS n FROM templates"
                          " WHERE owner_id = %s"),
            ("tokens", "SELECT count(*) AS n FROM personal_access_tokens"
                       " WHERE user_id = %s"),
            ("custom", "SELECT count(*) AS n FROM foods WHERE source ="
                       " 'custom' AND origin_data->>'created_by' = %s"),
            ("profile", "SELECT count(*) AS n FROM user_profile"
                        " WHERE user_id = %s"),
        ):
            params = (str(uid),) if label == "custom" else (uid,)
            out[label] = conn.execute(sql, params).fetchone()["n"]
    return out


def test_delete_requires_yes_or_dry_run(client, cli, feed_password, capsys):
    feed_password("cli-pass-123", "cli-pass-123")
    cli.main(["create", "delplain", "--role", "user"])
    assert cli.main(["delete", "delplain"]) == 0  # unconfirmed = preview
    out = capsys.readouterr().out
    assert "would delete account delplain" in out
    assert "NO CHANGES MADE" in out
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE username = 'delplain'") \
            .fetchone() is not None


def test_delete_dry_run_reports_cascade_counts(client, cli, feed_password,
                                               capsys):
    feed_password("cli-pass-123", "cli-pass-123")
    cli.main(["create", "deldry", "--role", "user"])
    uid = _seed_owned_data("deldry")
    assert cli.main(["delete", "deldry", "--dry-run"]) == 0
    out = capsys.readouterr().out
    assert "meals=1 templates=1 tokens=1 custom_foods=1" in out
    assert _owned_counts(uid)["meals"] == 1  # untouched
    assert not _audit_rows("user.delete")


def test_delete_cascades_and_audits(client, cli, feed_password, capsys):
    feed_password("cli-pass-123", "cli-pass-123")
    cli.main(["create", "delgone", "--role", "user"])
    uid = _seed_owned_data("delgone")
    assert _owned_counts(uid) == {"meals": 1, "items": 1, "templates": 1,
                                  "tokens": 1, "custom": 1, "profile": 1}
    assert cli.main(["delete", "delgone", "--yes"]) == 0
    out = capsys.readouterr().out
    assert "deleted account delgone" in out
    counts = _owned_counts(uid)
    assert set(counts.values()) == {0}, f"cascade left rows behind: {counts}"
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE id = %s", (uid,)) \
            .fetchone() is None
        # settings row rode the FK cascade too
        assert conn.execute("SELECT 1 FROM user_settings WHERE user_id = %s",
                            (uid,)).fetchone() is None
    rows = _audit_rows("user.delete")
    assert rows and rows[-1]["detail"].startswith("username=delgone")
    # target SET NULL keeps the trail but detaches the account
    assert rows[-1]["target_user_id"] is None


def test_delete_refuses_the_last_active_admin(client, cli, capsys):
    assert cli.main(["delete", ADMIN_USER, "--yes"]) == 1
    err = capsys.readouterr().err
    assert "last ACTIVE admin" in err
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE username = %s",
                            (ADMIN_USER,)).fetchone() is not None


def test_delete_second_admin_is_allowed(client, cli, feed_password, capsys):
    feed_password("cli-pass-123", "cli-pass-123")
    cli.main(["create", "admin2", "--role", "admin"])
    uid = _uid("admin2")
    assert cli.main(["delete", "admin2", "--yes"]) == 0
    with sync_conn() as conn:
        assert conn.execute("SELECT count(*) AS n FROM users"
                            " WHERE role = 'admin' AND status = 'active'") \
            .fetchone()["n"] >= 1
        assert conn.execute("SELECT 1 FROM users WHERE id = %s", (uid,)) \
            .fetchone() is None


def test_delete_custom_product_keeps_diary_snapshots(client, cli,
                                                     feed_password, capsys):
    """The explicit custom-food delete rides food cascades; OTHER users'
    logged lines keep their frozen snapshots via meal_items SET NULL."""
    feed_password(*(["cli-pass-123"] * 4))
    cli.main(["create", "delkeep", "--role", "user"])
    cli.main(["create", "observer", "--role", "user"])
    uid = _seed_owned_data("delkeep")
    other = _uid("observer")
    with sync_conn() as conn:
        food = conn.execute(
            "SELECT id FROM foods WHERE source = 'custom'"
            " AND origin_data->>'created_by' = %s", (str(uid),)
        ).fetchone()["id"]
        meal = conn.execute(
            "INSERT INTO meals (user_id, date, time, meal_name, quantity,"
            " unit, calories, created_at) VALUES (%s, '2026-12-02', '08:00',"
            " 'Observer bowl', 1, 'g', 10, now()) RETURNING id",
            (other,)).fetchone()["id"]
        conn.execute(
            "INSERT INTO meal_items (meal_id, position, label, grams, unit,"
            " food_id, macro_snapshot) VALUES (%s, 0, 'Del bowl line', 100,"
            " 'g', %s, '{\"calories\": 500}'::jsonb)", (meal, food))
    assert cli.main(["delete", "delkeep", "--yes"]) == 0
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT food_id, label FROM meal_items WHERE meal_id = %s",
            (meal,)).fetchone()
        assert row["food_id"] is None          # SET NULL, history intact
        assert row["label"] == "Del bowl line"
        assert conn.execute("SELECT 1 FROM foods WHERE id = %s",
                            (food,)).fetchone() is None


# ------------------------------------------------- review-round blocking pins --


def _audit_last(detail_like: str):
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT * FROM admin_audit_log WHERE action = 'user.delete'"
            " ORDER BY id DESC LIMIT 1").fetchall()
    assert rows, "no user.delete audit row"
    assert detail_like in rows[-1]["detail"], rows[-1]["detail"]
    return rows[-1]


def test_delete_admin_who_approved_accounts_clears_refs(client, cli,
                                                        feed_password, capsys):
    """BL-1: users.approved_by is NO ACTION — the delete must NULL approvals
    first (timestamps survive), not die on a ForeignKeyViolation."""
    feed_password(*(["cli-pass-123"] * 4))
    cli.main(["create", "approver", "--role", "admin"])
    cli.main(["create", "approved", "--role", "user"])
    appr = _uid("approver")
    with sync_conn() as conn:  # production stamp: approve_user sets approved_by
        conn.execute("UPDATE users SET approved_by = %s, approved_at = now()"
                     " WHERE username = 'approved'", (appr,))
    # dry-run mirrors the count (fix-round requirement)
    assert cli.main(["delete", "approver", "--dry-run"]) == 0
    assert "approval refs cleared: 1" in capsys.readouterr().out
    assert cli.main(["delete", "approver", "--yes"]) == 0
    out = capsys.readouterr().out
    assert "Traceback" not in out and "Traceback" not in capsys.readouterr().err
    with sync_conn() as conn:
        row = conn.execute("SELECT approved_by, approved_at FROM users"
                           " WHERE username = 'approved'").fetchone()
        assert row["approved_by"] is None          # refs cleared
        assert row["approved_at"] is not None      # the fact survives
        assert conn.execute("SELECT 1 FROM users WHERE id = %s",
                            (appr,)).fetchone() is None
    _audit_last("approvals_cleared=1")


def test_delete_refused_by_foreign_shared_template_line(client, cli,
                                                        feed_password, capsys):
    """BL-2: a FOREIGN template line referencing the target's custom product
    (NO ACTION on template_items.food_id) refuses with the blocking ids —
    and the transaction rolls everything back."""
    feed_password(*(["cli-pass-123"] * 4))
    cli.main(["create", "victim2", "--role", "user"])
    cli.main(["create", "keeper", "--role", "user"])
    uid = _seed_owned_data("victim2")
    keeper = _uid("keeper")
    with sync_conn() as conn:
        food = conn.execute(
            "SELECT id FROM foods WHERE source = 'custom'"
            " AND origin_data->>'created_by' = %s", (str(uid),)
        ).fetchone()["id"]
        tpl = conn.execute(
            "INSERT INTO templates (owner_id, name, servings, created_at,"
            " updated_at) VALUES (%s, 'Keeper bowl', 1, now(), now())"
            " RETURNING id", (keeper,)).fetchone()["id"]
        conn.execute(
            "INSERT INTO template_items (template_id, position, food_id, grams)"
            " VALUES (%s, 0, %s, 100)", (tpl, food))
    assert cli.main(["delete", "victim2", "--yes"]) == 1
    err = capsys.readouterr().err
    assert "Traceback" not in err
    assert f"#{tpl}" in err and "--force-detach" in err
    # refusal rolled back completely: account, product and the keeper line live
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE id = %s",
                            (uid,)).fetchone() is not None
        assert conn.execute("SELECT 1 FROM foods WHERE id = %s",
                            (food,)).fetchone() is not None
        assert conn.execute("SELECT 1 FROM template_items WHERE template_id"
                            " = %s AND food_id = %s", (tpl, food)).fetchone()


def test_force_detach_drops_only_blocking_lines(client, cli, feed_password,
                                                capsys):
    """BL-2 (flag): --force-detach deletes exactly the blocking template
    LINES — the foreign template itself (and its other lines) survive."""
    feed_password(*(["cli-pass-123"] * 4))
    cli.main(["create", "victim3", "--role", "user"])
    cli.main(["create", "keeper3", "--role", "user"])
    uid = _seed_owned_data("victim3")
    keeper = _uid("keeper3")
    with sync_conn() as conn:
        food = conn.execute(
            "SELECT id FROM foods WHERE source = 'custom'"
            " AND origin_data->>'created_by' = %s", (str(uid),)
        ).fetchone()["id"]
        tpl = conn.execute(
            "INSERT INTO templates (owner_id, name, servings, created_at,"
            " updated_at) VALUES (%s, 'Keeper bowl', 1, now(), now())"
            " RETURNING id", (keeper,)).fetchone()["id"]
        conn.execute(
            "INSERT INTO template_items (template_id, position, food_id, grams)"
            " VALUES (%s, 0, %s, 100)", (tpl, food))
        other_food = conn.execute(
            "INSERT INTO foods (source, source_id, calories) VALUES"
            " ('off', 'keeper-code', 10) RETURNING id").fetchone()["id"]
        conn.execute(
            "INSERT INTO template_items (template_id, position, food_id, grams)"
            " VALUES (%s, 1, %s, 50)", (tpl, other_food))
    assert cli.main(["delete", "victim3", "--yes", "--force-detach"]) == 0
    out = capsys.readouterr().out
    assert "Traceback" not in out
    assert "detached 1 foreign shared-template line" in out
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE id = %s",
                            (uid,)).fetchone() is None
        lines = conn.execute("SELECT food_id FROM template_items WHERE"
                             " template_id = %s ORDER BY position",
                             (tpl,)).fetchall()
        assert [r["food_id"] for r in lines] == [other_food]  # only the blocking one went
    _audit_last("detached_lines=1")


def test_delete_suspended_last_admin_wording(client, cli, capsys):
    """Item 6: an inactive sole-admin refuses with the honest reason (no
    ACTIVE admin would remain), not the active-admin sentence."""
    # suspend the bootstrap admin first (actor None: CLI may suspend anyone)
    assert cli.main(["suspend", ADMIN_USER, "--reason", "drill"]) == 0
    assert cli.main(["delete", ADMIN_USER, "--yes"]) == 1
    err = capsys.readouterr().err
    assert "NO active admin exists or would remain" in err
    assert "Traceback" not in err
    with sync_conn() as conn:
        assert conn.execute("SELECT 1 FROM users WHERE username = %s",
                            (ADMIN_USER,)).fetchone() is not None


def test_delete_database_failure_is_worded_no_traceback(cli, capsys,
                                                        monkeypatch):
    """BL-3: a raw psycopg.Error from the delete path prints the worded
    one-liner (class + sqlstate), never a traceback, never a DSN fragment."""
    import psycopg as _psycopg

    async def _boom(*a, **k):
        # IntegrityError (NOT an OperationalError subclass) — must land in the
        # generic BL-3 arm, not the connection arm.
        raise _psycopg.errors.ForeignKeyViolation(
            "update or delete on table foods violates foreign key constraint")

    monkeypatch.setattr(__import__("app.users", fromlist=["users"]),
                        "delete_user", _boom)
    # go through the CLI dispatch (cmd_delete calls users.delete_user live)
    assert cli.main(["delete", ADMIN_USER, "--yes"]) == 1
    err = capsys.readouterr().err
    assert err.startswith("error: database failure")
    assert "ForeignKeyViolation" in err and "23503" in err
    assert "Traceback" not in err


def test_audit_actions_tuple_covers_every_emitted_literal():
    """Item 5: the authoritative vocabulary must contain every action string
    the code actually writes (grep-driven; dynamic f-string actions are not
    literals and are covered by their own route tests)."""
    import pathlib
    import re as _re

    from app.users import AUDIT_ACTIONS
    from app.templates import TEMPLATE_AUDIT_ACTIONS

    root = pathlib.Path(__file__).resolve().parents[1] / "app"
    src = "\n".join(p.read_text(encoding="utf-8")
                   for p in [root, root / "routers"]
                   for p in sorted(p.glob("*.py")))
    emitted = set(_re.findall(
        r'record_audit\(\s*conn,\s*[^,]+,\s*"([a-z_.]+)"', src))
    emitted |= set(_re.findall(
        r'_record_template_audit\(\s*conn,\s*[^,]+,\s*"([a-z_.]+)"', src))
    assert emitted, "the scan found no audit actions at all (pattern drift)"
    vocab = set(AUDIT_ACTIONS) | set(TEMPLATE_AUDIT_ACTIONS)
    assert emitted <= vocab, f"emitted but unlisted: {emitted - vocab}"
    assert "user.delete" in AUDIT_ACTIONS
