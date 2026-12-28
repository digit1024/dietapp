"""Explicit consent to health-data processing (GDPR Art. 9), migration 0014."""

import pytest
from conftest import (
    create_user,
    grant_health_consent,
    login_headers,
    sample_meal,
    sync_conn,
    user_id_of,
)
from test_onboarding import COMPLETE_URL, PREVIEW_URL, PROFILE_URL, onboard

from app import profile
from app.user_settings import DEFAULT_GOALS

CONSENT = "/api/v1/me/health-consent"
SKIP = "/api/v1/me/onboarding/skip"
PASS = "alice-pass-123"


@pytest.fixture
def alice(client):
    create_user("alice", PASS)
    return login_headers(client, "alice", PASS)


def bundle(client, headers):
    r = client.get(PROFILE_URL, headers=headers)
    assert r.status_code == 200, r.text
    return r.json()


def test_nothing_is_accepted_without_consent(client, alice):
    assert bundle(client, alice)["health_consent"] == {
        "granted": False, "version": None, "granted_at": None,
        "current_version": profile.HEALTH_CONSENT_VERSION,
    }
    for method, url in (("post", PREVIEW_URL), ("post", COMPLETE_URL), ("put", PROFILE_URL)):
        r = getattr(client, method)(url, headers=alice, json=onboard())
        assert r.status_code == 403, url
        error = r.json()["error"]
        assert error["code"] == "health_consent_required"
        # Older apps print this verbatim, so it has to say what to do.
        assert "Update the app" in error["message"]
    with sync_conn() as conn:
        assert conn.execute("SELECT count(*) AS n FROM user_profile").fetchone()["n"] == 0


def test_consent_stores_time_and_version_and_opens_setup(client, alice):
    grant_health_consent(client, alice)
    consent = bundle(client, alice)["health_consent"]
    assert consent["granted"] is True
    assert consent["version"] == profile.HEALTH_CONSENT_VERSION
    assert consent["granted_at"]
    # Agreeing again keeps the first time: that is when consent was given.
    with sync_conn() as conn:
        conn.execute("UPDATE health_consents SET granted_at = '2026-01-02T03:04:05Z'")
    grant_health_consent(client, alice)
    assert bundle(client, alice)["health_consent"]["granted_at"] == "2026-01-02T03:04:05"
    assert client.post(COMPLETE_URL, headers=alice, json=onboard()).status_code == 200


def test_consent_to_another_text_is_refused(client, alice):
    r = client.post(CONSENT, headers=alice, json={"version": "0-old"})
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "consent_version_mismatch"
    assert bundle(client, alice)["health_consent"]["granted"] is False
    assert client.post(CONSENT, headers=alice, json={}).status_code == 422
    assert client.post(CONSENT, json={"version": "1"}).status_code == 401


def test_a_new_text_version_asks_again_but_deletes_nothing(client, alice, monkeypatch):
    grant_health_consent(client, alice)
    client.post(COMPLETE_URL, headers=alice, json=onboard())
    monkeypatch.setattr(profile, "HEALTH_CONSENT_VERSION", "2")
    after = bundle(client, alice)
    assert after["health_consent"]["granted"] is False
    assert after["profile"] is not None
    assert client.put(PROFILE_URL, headers=alice, json=onboard()).status_code == 403
    assert client.post(CONSENT, headers=alice, json={"version": "2"}).status_code == 200
    assert client.put(PROFILE_URL, headers=alice, json=onboard()).status_code == 200


def test_existing_user_without_consent_keeps_diary_and_plan(client, alice):
    """Everyone who finished setup before 0014."""
    grant_health_consent(client, alice)
    client.post(COMPLETE_URL, headers=alice, json=onboard())
    with sync_conn() as conn:
        conn.execute("DELETE FROM health_consents")
    b = bundle(client, alice)
    assert b["onboarding"]["setup"] == "done"
    assert b["profile"]["weight_kg"] == 72 and b["plan"] is not None
    assert client.post("/api/v1/meals", headers=alice, json=sample_meal()).status_code == 201
    assert client.get("/api/v1/me/settings", headers=alice).status_code == 200


def test_withdrawing_deletes_the_profile_and_keeps_the_meals(client, alice):
    grant_health_consent(client, alice)
    client.post(COMPLETE_URL, headers=alice, json=onboard())
    client.post("/api/v1/meals", headers=alice, json=sample_meal())

    assert client.delete(CONSENT, headers=alice).status_code == 204

    b = bundle(client, alice)
    assert b["health_consent"]["granted"] is False
    assert b["profile"] is None and b["plan"] is None
    # Still set up: the diary must not disappear behind the setup wizard.
    assert b["onboarding"]["completed_at"] is not None
    assert b["onboarding"]["setup"] == "legacy"
    assert client.get("/api/v1/meals", headers=alice).json()["total"] == 1
    goals = client.get("/api/v1/me/settings", headers=alice).json()["goals"]
    assert goals == DEFAULT_GOALS  # the targets were derived from the profile
    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        for table in ("user_profile", "health_consents"):
            assert conn.execute(
                f"SELECT count(*) AS n FROM {table} WHERE user_id = %s", (uid,)
            ).fetchone()["n"] == 0
    assert client.delete(CONSENT, headers=alice).status_code == 204  # idempotent

    # And back again.
    grant_health_consent(client, alice)
    r = client.put(PROFILE_URL, headers=alice, json=onboard())
    assert r.status_code == 200 and r.json()["onboarding"]["setup"] == "done"


def test_withdrawing_without_a_profile_keeps_custom_goals(client, alice):
    grant_health_consent(client, alice)
    client.put("/api/v1/me/settings", headers=alice, json={"goals": {"calorie_goal": 1999}})
    assert client.delete(CONSENT, headers=alice).status_code == 204
    goals = client.get("/api/v1/me/settings", headers=alice).json()["goals"]
    assert goals["calorie_goal"] == 1999


def test_setup_can_be_skipped_without_consent(client, alice):
    r = client.post(SKIP, headers=alice)
    assert r.status_code == 200, r.text
    assert r.json()["onboarding"]["setup"] == "legacy"
    assert r.json()["profile"] is None
    assert client.post(SKIP, headers=alice).status_code == 409
    assert client.post("/api/v1/meals", headers=alice, json=sample_meal()).status_code == 201


def test_undisclosed_safety_answers_give_the_safe_plan(client, alice):
    grant_health_consent(client, alice)
    r = client.post(COMPLETE_URL, headers=alice, json=onboard(safety_flags=["not_disclosed"]))
    assert r.status_code == 200, r.text
    assert r.json()["profile"]["plan_mode"] == "maintain"  # although the goal is "lose"
    assert r.json()["profile"]["safety_flags"] == ["not_disclosed"]
    assert r.json()["plan"]["effective_rate_kg_per_week"] is None
    r = client.put(PROFILE_URL, headers=alice, json=onboard(
        safety_flags=["not_disclosed"], targets={"calorie_goal": 900}))
    assert r.json()["error"]["code"] == "safety_override_custom_targets"
    r = client.put(PROFILE_URL, headers=alice, json=onboard(
        safety_flags=["not_disclosed", "eating_disorder_history"]))
    assert r.status_code == 422
    # Answering later restores the requested goal.
    r = client.put(PROFILE_URL, headers=alice, json=onboard(safety_flags=[]))
    assert r.json()["profile"]["plan_mode"] == "lose"
