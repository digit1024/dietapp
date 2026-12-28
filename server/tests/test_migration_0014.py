"""0013 -> 0014 -> 0013 on a database that already has users and profiles."""

import psycopg
import pytest
from test_migration_p6a import _conn, _down, _settings, _to, mig_db  # noqa: F401

from app.db import _current_revision


def _plant(url):
    with _conn(url) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash,"
                     " onboarding_completed_at, onboarding_version) OVERRIDING SYSTEM VALUE"
                     " VALUES (1, 'u1', 'x', now(), 1), (2, 'u2', 'x', now(), 1)")
        for uid, year, flags in ((1, 1990, ["eating_disorder_history"]), (2, 2010, [])):
            conn.execute(
                "INSERT INTO user_profile (user_id, sex, birth_year, height_cm, weight_kg,"
                " activity_level, goal_type, plan_mode, diet_style, safety_flags)"
                " VALUES (%s, 'female', %s, 170, 70, 'light', 'maintain', 'maintain',"
                " 'balanced', %s)", (uid, year, flags))
        conn.execute("INSERT INTO oauth_grants (user_id, client_id, scopes, resource,"
                     " expires_at) VALUES (1, 'c', 'mcp', 'r', now() + interval '1 day')")


def _profiles(url):
    with _conn(url) as conn:
        return conn.execute("SELECT * FROM user_profile ORDER BY user_id").fetchall()


def test_upgrade_and_downgrade_keep_existing_rows(mig_db):  # noqa: F811
    _to(mig_db, "0013")
    _plant(mig_db)
    before = _profiles(mig_db)

    _to(mig_db, "0014")
    assert _current_revision(_settings(mig_db)) == "0014"
    assert _profiles(mig_db) == before
    with _conn(mig_db) as conn:
        # Nobody is assumed to have consented.
        assert conn.execute("SELECT count(*) FROM health_consents").fetchone() == (0,)
        assert conn.execute("SELECT count(*) FROM oauth_grants").fetchone() == (1,)
        conn.execute("INSERT INTO health_consents (user_id, policy_version) VALUES (1, '1')")
        conn.execute("UPDATE user_profile SET safety_flags = '{not_disclosed}' WHERE user_id = 2")
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute("UPDATE user_profile SET safety_flags = '{other}' WHERE user_id = 2")

    _down(mig_db, 1)
    assert _current_revision(_settings(mig_db)) == "0013"
    # not_disclosed has no old equivalent; it is dropped, never turned into a condition.
    assert _profiles(mig_db) == before
    with _conn(mig_db) as conn:
        assert conn.execute("SELECT to_regclass('health_consents')").fetchone() == (None,)
        with pytest.raises(psycopg.errors.CheckViolation):
            conn.execute("UPDATE user_profile SET safety_flags = '{not_disclosed}'")
    _to(mig_db, "head")  # and up again


def test_consent_goes_with_the_account(mig_db):  # noqa: F811
    _to(mig_db, "0014")
    with _conn(mig_db) as conn:
        conn.execute("INSERT INTO users (id, username, password_hash)"
                     " OVERRIDING SYSTEM VALUE VALUES (1, 'u1', 'x')")
        conn.execute("INSERT INTO health_consents (user_id, policy_version) VALUES (1, '1')")
        conn.execute("DELETE FROM users WHERE id = 1")
        assert conn.execute("SELECT count(*) FROM health_consents").fetchone() == (0,)
