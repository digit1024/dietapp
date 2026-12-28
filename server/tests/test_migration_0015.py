"""0014 -> 0015 -> 0014 on a database that already has accounts."""

import psycopg
import pytest
from test_migration_p6a import _conn, _down, _settings, _to, mig_db  # noqa: F401

from app.db import _current_revision


def _users(url, columns):
    with _conn(url) as conn:
        return conn.execute(f"SELECT {columns} FROM users ORDER BY id").fetchall()


def test_upgrade_and_downgrade_keep_existing_accounts(mig_db):  # noqa: F811
    _to(mig_db, "0014")
    with _conn(mig_db) as conn:
        conn.execute("INSERT INTO users (id, username, email, password_hash, status)"
                     " OVERRIDING SYSTEM VALUE VALUES (1, 'u1', 'a@example.com', 'x', 'active'),"
                     " (2, 'u2', NULL, 'x', 'pending'), (3, 'u3', NULL, 'x', 'suspended')")
        conn.execute("INSERT INTO health_consents (user_id, policy_version) VALUES (1, '1')")
        old = ", ".join(r[0] for r in conn.execute(
            "SELECT column_name FROM information_schema.columns WHERE table_name = 'users'"
            " AND table_schema = current_schema() ORDER BY ordinal_position").fetchall())
    before = _users(mig_db, old)

    _to(mig_db, "0015")
    assert _current_revision(_settings(mig_db)) == "0015"
    assert _users(mig_db, old) == before
    # No old address counts as proven, and old sessions (epoch 0) stay valid.
    assert set(_users(mig_db, "email_verified_at, session_epoch")) == {(None, 0)}
    with _conn(mig_db) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash, status)"
                     " OVERRIDING SYSTEM VALUE VALUES (4, 'u4', 'x', 'unconfirmed')")
        conn.execute("INSERT INTO email_codes (user_id, purpose, email)"
                     " VALUES (4, 'signup', 'b@example.com'), (1, 'reset', 'a@example.com')")
        conn.execute("INSERT INTO mail_sends (address_hash, kind) VALUES ('h', 'signup')")
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute("UPDATE users SET status = 'other' WHERE id = 4")

    _down(mig_db, 1)
    assert _current_revision(_settings(mig_db)) == "0014"
    assert _users(mig_db, old) == before  # only the never-confirmed account is gone
    with _conn(mig_db) as conn:
        assert conn.execute("SELECT to_regclass('email_codes'), to_regclass('mail_sends')"
                            ).fetchone() == (None, None)
        assert conn.execute("SELECT count(*) FROM health_consents").fetchone() == (1,)
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute("UPDATE users SET status = 'unconfirmed' WHERE id = 1")
    _to(mig_db, "head")  # and up again


def test_codes_go_with_the_account(mig_db):  # noqa: F811
    _to(mig_db, "0015")
    with _conn(mig_db) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash)"
                     " OVERRIDING SYSTEM VALUE VALUES (1, 'u1', 'x')")
        conn.execute("INSERT INTO email_codes (user_id, purpose, email)"
                     " VALUES (1, 'reset', 'a@example.com')")
        conn.execute("DELETE FROM users WHERE id = 1")
        assert conn.execute("SELECT count(*) FROM email_codes").fetchone() == (0,)
