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
                "set-role", "set-quota", "reset-password"):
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
