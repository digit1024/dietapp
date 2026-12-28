"""Onboarding profile + plan HTTP surface (docs/ONBOARDING.md).

Covers completion/preview/update/reset, the computed plan, validation, the
admin ``setup`` derivation (account metadata only), and tenancy.
"""

import asyncio
import re
from datetime import date, timedelta

import psycopg
import pytest
from conftest import (
    DB_SCHEMA,
    TEST_DATABASE_URL,
    create_user,
    grant_health_consent,
    login_headers,
    sample_meal,
    seed_meals,
    sync_conn,
    user_id_of,
)
from psycopg import sql as pg_sql
from psycopg.rows import dict_row

from app import plan, profile
from app.config import get_settings
from app.user_settings import DEFAULT_GOALS

ALICE_PASS = "alice-pass-123"
BOB_PASS = "bob-pass-1234"

PROFILE_URL = "/api/v1/me/profile"
COMPLETE_URL = "/api/v1/me/onboarding"
PREVIEW_URL = "/api/v1/me/onboarding/preview"
RESET_URL = "/api/v1/me/onboarding/reset"

ONBOARD = {
    "sex": "female",
    "age": 32,
    "height_cm": 168,
    "weight_kg": 72,
    "activity_level": "light",
    "goal_type": "lose",
    "goal_weight_kg": 65,
    "goal_rate_kg_per_week": 0.25,
    "diet_style": "balanced",
    "safety_flags": [],
}


def onboard(**overrides) -> dict:
    return {**ONBOARD, **overrides}


# The pinned worked example. Hardcoded on purpose: the HTTP contract must not
# be derived from the implementation it is supposed to pin.
WORKED_GOALS = {
    "calorie_goal": 1720,
    "protein_goal": 129,
    "carbs_goal": 170,
    "fat_goal": 58,
    "fiber_goal": 24,
    "sugar_goal": 43,
}
WORKED_DAYS = 196  # 7 kg at 0.25 kg/week


def worked_projected_date() -> str:
    return (date.today() + timedelta(days=WORKED_DAYS)).isoformat()


@pytest.fixture
def alice(client):
    create_user("alice", ALICE_PASS)
    headers = login_headers(client, "alice", ALICE_PASS)
    grant_health_consent(client, headers)
    return headers


@pytest.fixture
def bob(client):
    create_user("bob", BOB_PASS)
    headers = login_headers(client, "bob", BOB_PASS)
    grant_health_consent(client, headers)
    return headers


def plant_minor_profile(uid: int) -> None:
    """A 17-year-old's completed profile, as the server stored it before 18+."""
    with sync_conn() as conn:
        conn.execute(
            "INSERT INTO user_profile (user_id, sex, birth_year, height_cm, weight_kg,"
            " activity_level, goal_type, plan_mode, diet_style)"
            " VALUES (%s, 'female', %s, 168, 72, 'light', 'lose', 'maintain', 'balanced')",
            (uid, date.today().year - 17),
        )
        conn.execute(
            "UPDATE users SET onboarding_completed_at = now(), onboarding_version = 1"
            " WHERE id = %s", (uid,),
        )


def _complete(client, headers, payload=None):
    r = client.post(COMPLETE_URL, headers=headers, json=payload or ONBOARD)
    assert r.status_code == 200, r.text
    return r.json()


# ---------------------------------------------------------------------------
# Pending new account.
# ---------------------------------------------------------------------------

def test_new_account_bundle_is_pending_and_empty(client, alice):
    r = client.get(PROFILE_URL, headers=alice)
    assert r.status_code == 200
    body = r.json()
    consent = body.pop("health_consent")  # tests/test_health_consent.py
    assert consent["granted"] is True
    assert body == {
        "onboarding": {
            "completed_at": None,
            "version": 0,
            "required": True,
            "setup": "pending",
        },
        "profile": None,
        "plan": None,
    }
    assert "user_id" not in r.text


def test_profile_requires_auth(client):
    assert client.get(PROFILE_URL).status_code == 401
    assert client.post(COMPLETE_URL, json=ONBOARD).status_code == 401
    assert client.post(PREVIEW_URL, json=ONBOARD).status_code == 401
    assert client.put(PROFILE_URL, json=ONBOARD).status_code == 401
    assert client.post(RESET_URL).status_code == 401


def test_required_flag_is_exposed_from_settings(client, alice, monkeypatch):
    import app.routers.profile as profile_router

    monkeypatch.setattr(
        profile_router,
        "get_settings",
        lambda: get_settings().model_copy(update={"onboarding_required": False}),
    )
    body = client.get(PROFILE_URL, headers=alice).json()
    assert body["onboarding"]["required"] is False


# ---------------------------------------------------------------------------
# Completion.
# ---------------------------------------------------------------------------

def test_complete_happy_path_persists_profile_goals_and_completion(client, alice):
    body = _complete(client, alice)

    assert body["onboarding"]["setup"] == "done"
    assert body["onboarding"]["version"] == 1
    completed_at = body["onboarding"]["completed_at"]
    assert completed_at is not None
    # The project's one temporal wire format: %Y-%m-%dT%H:%M:%S (UTC), no
    # fractional seconds or offset suffix.
    assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}", completed_at)
    assert body["profile"] == {
        "sex": "female",
        "birth_year": date.today().year - 32,
        "height_cm": 168,
        "weight_kg": 72,
        "activity_level": "light",
        "goal_type": "lose",
        "plan_mode": "lose",
        "goal_weight_kg": 65,
        "goal_rate_kg_per_week": 0.25,
        "diet_style": "balanced",
        "safety_flags": [],
        "plan_formula_version": plan.PLAN_FORMULA_VERSION,
    }
    assert body["plan"]["source"] == "calculated"
    assert body["plan"]["goals"] == WORKED_GOALS
    assert body["plan"]["effective_rate_kg_per_week"] == 0.25
    assert body["plan"]["projected_date"] == worked_projected_date()
    assert body["plan"]["bmr"] == 1449
    assert body["plan"]["tdee"] == 1992

    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        user = conn.execute(
            "SELECT onboarding_completed_at, onboarding_version FROM users"
            " WHERE id = %s", (uid,)
        ).fetchone()
        profile_row = conn.execute(
            "SELECT * FROM user_profile WHERE user_id = %s", (uid,)
        ).fetchone()
        settings = conn.execute(
            "SELECT calorie_goal, protein_goal, carbs_goal, fat_goal, fiber_goal,"
            " sugar_goal, goals_source FROM user_settings WHERE user_id = %s",
            (uid,),
        ).fetchone()
    assert user["onboarding_completed_at"] is not None
    assert user["onboarding_version"] == 1
    assert profile_row["plan_mode"] == "lose"
    assert profile_row["safety_flags"] == []
    assert {field: settings[field] for field in plan.GOAL_FIELDS} == WORKED_GOALS
    assert settings["goals_source"] == "calculated"

    # The existing settings surface now serves the calculated plan.
    settings_body = client.get("/api/v1/me/settings", headers=alice).json()
    assert settings_body["goals"] == WORKED_GOALS


def test_completing_twice_is_already_onboarded(client, alice):
    _complete(client, alice)
    r = client.post(COMPLETE_URL, headers=alice, json=ONBOARD)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "already_onboarded"


def test_complete_is_atomic_when_a_later_write_fails(client, alice, monkeypatch):
    """A failure after the profile upsert must roll the whole transaction back."""
    async def boom(*args, **kwargs):
        raise profile.InvalidProfile("injected goals-write failure")

    monkeypatch.setattr(profile, "_write_goals", boom)
    r = client.post(COMPLETE_URL, headers=alice, json=ONBOARD)
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "validation_error"

    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        user = conn.execute(
            "SELECT onboarding_completed_at, onboarding_version FROM users"
            " WHERE id = %s", (uid,)
        ).fetchone()
        profile_count = conn.execute(
            "SELECT COUNT(*) AS c FROM user_profile WHERE user_id = %s", (uid,)
        ).fetchone()["c"]
        settings = conn.execute(
            "SELECT calorie_goal, goals_source FROM user_settings WHERE user_id = %s",
            (uid,),
        ).fetchone()
    assert user["onboarding_completed_at"] is None
    assert user["onboarding_version"] == 0
    assert profile_count == 0
    assert settings["calorie_goal"] is None
    assert settings["goals_source"] == "default"


def test_update_before_completion_is_not_onboarded(client, alice):
    r = client.put(PROFILE_URL, headers=alice, json=ONBOARD)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "not_onboarded"


# ---------------------------------------------------------------------------
# Update: recompute, keep completion, safety transitions, custom targets.
# ---------------------------------------------------------------------------

def test_update_recomputes_goals_and_keeps_completion(client, alice):
    first = _complete(client, alice)
    completed_at = first["onboarding"]["completed_at"]

    r = client.put(
        PROFILE_URL, headers=alice,
        json=onboard(activity_level="moderate", goal_rate_kg_per_week=0.5),
    )
    assert r.status_code == 200
    body = r.json()
    assert body["onboarding"]["completed_at"] == completed_at
    assert body["onboarding"]["version"] == 1
    assert body["onboarding"]["setup"] == "done"
    assert body["profile"]["activity_level"] == "moderate"
    assert body["profile"]["goal_rate_kg_per_week"] == 0.5
    assert body["plan"]["source"] == "calculated"
    assert body["plan"]["goals"] != first["plan"]["goals"]

    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        row = conn.execute(
            "SELECT calorie_goal, goals_source FROM user_settings WHERE user_id = %s",
            (uid,),
        ).fetchone()
    assert row["calorie_goal"] == body["plan"]["goals"]["calorie_goal"]
    assert row["goals_source"] == "calculated"


def test_legacy_completion_upgrades_to_v1_on_profile_update(client):
    create_user("legacyflow", "legacy-pass-123")
    with sync_conn() as conn:
        uid = user_id_of(conn, "legacyflow")
        conn.execute(
            "UPDATE users SET onboarding_completed_at = now(),"
            " onboarding_version = 0 WHERE id = %s",
            (uid,),
        )
        before = conn.execute(
            "SELECT onboarding_completed_at FROM users WHERE id = %s", (uid,)
        ).fetchone()["onboarding_completed_at"]

    headers = login_headers(client, "legacyflow", "legacy-pass-123")
    grant_health_consent(client, headers)
    r = client.put(PROFILE_URL, headers=headers, json=ONBOARD)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["onboarding"]["version"] == 1
    assert body["onboarding"]["setup"] == "done"
    assert body["profile"]["plan_mode"] == "lose"
    assert body["plan"]["goals"] == WORKED_GOALS

    with sync_conn() as conn:
        row = conn.execute(
            "SELECT onboarding_completed_at, onboarding_version FROM users"
            " WHERE id = %s", (uid,)
        ).fetchone()
        profile_count = conn.execute(
            "SELECT COUNT(*) AS c FROM user_profile WHERE user_id = %s", (uid,)
        ).fetchone()["c"]
    assert row["onboarding_completed_at"] == before
    assert row["onboarding_version"] == 1
    assert profile_count == 1

    # A second update is a normal plan edit and must not bump the version again.
    again = client.put(
        PROFILE_URL, headers=headers,
        json=onboard(goal_rate_kg_per_week=0.5),
    )
    assert again.status_code == 200
    assert again.json()["onboarding"]["version"] == 1
    assert again.json()["onboarding"]["completed_at"] == body["onboarding"]["completed_at"]


def test_minor_lose_profile_stays_maintenance_after_age_rollover(client, monkeypatch):
    """A stored effective maintain plan must never be recomputed from intent.
    Minors can no longer sign up a profile, but rows from before the 18+ rule
    exist, so this one is planted."""
    uid = create_user("minor", "minor-pass-123")
    headers = login_headers(client, "minor", "minor-pass-123")
    plant_minor_profile(uid)
    r = client.get(PROFILE_URL, headers=headers)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["profile"]["plan_mode"] == "maintain"
    assert body["profile"]["goal_weight_kg"] is None
    assert body["profile"]["goal_rate_kg_per_week"] is None
    assert body["plan"]["effective_rate_kg_per_week"] is None
    assert body["plan"]["projected_date"] is None

    rollover = date.today() + timedelta(days=366)

    # Direct domain read with a future "today": the stored plan_mode, not the
    # stored goal_type intent, drives the calculation.
    async def fetch_bundle():
        conn = await psycopg.AsyncConnection.connect(
            TEST_DATABASE_URL, autocommit=True, row_factory=dict_row
        )
        try:
            await conn.execute(
                pg_sql.SQL("SET search_path TO {}, public").format(
                    pg_sql.Identifier(DB_SCHEMA)
                )
            )
            return await profile.get_bundle(conn, uid, required=True, today=rollover)
        finally:
            await conn.close()

    bundle = asyncio.run(fetch_bundle())
    assert bundle["profile"]["plan_mode"] == "maintain"
    assert bundle["plan"]["effective_rate_kg_per_week"] is None
    assert bundle["plan"]["projected_date"] is None

    # The HTTP GET must survive the same rollover (this used to be a 500).
    monkeypatch.setattr(
        profile, "_today",
        lambda value=None: rollover if value is None else value,
    )
    http = client.get(PROFILE_URL, headers=headers)
    assert http.status_code == 200, http.text
    rolled = http.json()
    assert rolled["profile"]["plan_mode"] == "maintain"
    assert rolled["plan"]["effective_rate_kg_per_week"] is None
    assert rolled["plan"]["projected_date"] is None


def test_safety_flag_edit_forces_maintenance_and_null_goal_fields(client, alice):
    _complete(client, alice)
    r = client.put(
        PROFILE_URL, headers=alice,
        json=onboard(
            goal_weight_kg=None,
            goal_rate_kg_per_week=None,
            safety_flags=["eating_disorder_history"],
        ),
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["profile"]["goal_type"] == "lose"  # intent is preserved
    assert body["profile"]["plan_mode"] == "maintain"
    assert body["profile"]["goal_weight_kg"] is None
    assert body["profile"]["goal_rate_kg_per_week"] is None
    assert body["profile"]["safety_flags"] == ["eating_disorder_history"]
    assert body["plan"]["effective_rate_kg_per_week"] is None
    assert body["plan"]["projected_date"] is None
    assert body["plan"]["goals"]["calorie_goal"] == round(body["plan"]["tdee"], -1)


def test_safety_override_rejects_custom_targets(client, alice):
    _complete(client, alice)
    r = client.put(
        PROFILE_URL, headers=alice,
        json=onboard(
            goal_weight_kg=None,
            goal_rate_kg_per_week=None,
            safety_flags=["eating_disorder_history"],
            targets={"calorie_goal": 1800},
        ),
    )
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "safety_override_custom_targets"
    # The rejected write changed nothing.
    body = client.get(PROFILE_URL, headers=alice).json()
    assert body["profile"]["plan_mode"] == "lose"


def test_clearing_a_flag_with_goal_fields_restores_the_loss_plan(client, alice):
    _complete(client, alice)
    client.put(
        PROFILE_URL, headers=alice,
        json=onboard(
            goal_weight_kg=None,
            goal_rate_kg_per_week=None,
            safety_flags=["pregnancy_breastfeeding"],
        ),
    )
    r = client.put(
        PROFILE_URL, headers=alice,
        json=onboard(
            safety_flags=[],
            goal_weight_kg=65,
            goal_rate_kg_per_week=0.25,
        ),
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["profile"]["safety_flags"] == []
    assert body["profile"]["plan_mode"] == "lose"
    assert body["profile"]["goal_weight_kg"] == 65
    assert body["plan"]["effective_rate_kg_per_week"] == 0.25
    assert body["plan"]["projected_date"] is not None


def test_flagged_underweight_user_can_complete_to_maintenance(client, alice):
    """The override discards goal weight/pace, so their shape must not block it."""
    r = client.post(
        COMPLETE_URL, headers=alice,
        json=onboard(
            weight_kg=45,
            height_cm=175,  # current BMI ~14.7
            goal_type="lose",
            goal_weight_kg=None,
            goal_rate_kg_per_week=None,
            safety_flags=["pregnancy_breastfeeding"],
        ),
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["profile"]["plan_mode"] == "maintain"
    assert body["profile"]["goal_type"] == "lose"
    assert body["profile"]["goal_weight_kg"] is None
    assert body["profile"]["goal_rate_kg_per_week"] is None
    assert body["profile"]["safety_flags"] == ["pregnancy_breastfeeding"]
    assert body["plan"]["effective_rate_kg_per_week"] is None
    assert body["plan"]["projected_date"] is None


@pytest.mark.parametrize("age", [13, 17])
def test_new_profiles_are_for_adults(client, alice, age):
    for method, url in (("post", PREVIEW_URL), ("post", COMPLETE_URL)):
        r = getattr(client, method)(url, headers=alice, json=onboard(age=age))
        assert r.status_code == 422, url
        # Readable as it is: older apps let a minor get this far.
        assert "18 or older" in r.json()["error"]["message"]
    assert client.get(PROFILE_URL, headers=alice).json()["profile"] is None
    _complete(client, alice, onboard(age=18))


def test_existing_minor_keeps_data_and_diary_but_cannot_edit_the_profile(client, alice):
    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
    plant_minor_profile(uid)
    before = client.get(PROFILE_URL, headers=alice).json()
    assert before["profile"]["plan_mode"] == "maintain"
    r = client.put(PROFILE_URL, headers=alice, json=onboard(age=17))
    assert r.status_code == 422
    assert client.get(PROFILE_URL, headers=alice).json() == before
    assert client.post(
        "/api/v1/meals", headers=alice, json=sample_meal()
    ).status_code == 201
    # Entering an adult age is an ordinary edit.
    r = client.put(PROFILE_URL, headers=alice, json=onboard(age=18))
    assert r.status_code == 200, r.text


def test_update_recomputes_source_calculated_unless_targets_supplied(client, alice):
    _complete(client, alice)
    custom = client.put(
        PROFILE_URL, headers=alice,
        json=onboard(targets={"calorie_goal": 1800}),
    )
    assert custom.status_code == 200
    assert custom.json()["plan"]["source"] == "custom"
    assert custom.json()["plan"]["goals"]["calorie_goal"] == 1800

    recalculated = client.put(PROFILE_URL, headers=alice, json=ONBOARD)
    assert recalculated.status_code == 200
    assert recalculated.json()["plan"]["source"] == "calculated"


def test_manual_goal_edit_marks_source_custom_until_recalculation(client, alice):
    _complete(client, alice)
    assert client.get(PROFILE_URL, headers=alice).json()["plan"]["source"] == "calculated"

    r = client.put(
        "/api/v1/me/settings", headers=alice,
        json={"goals": {"calorie_goal": 2100}},
    )
    assert r.status_code == 200
    assert r.json()["goals"]["calorie_goal"] == 2100

    # The settings save is custom provenance; the bundle must say so.
    bundle = client.get(PROFILE_URL, headers=alice).json()
    assert bundle["plan"]["source"] == "custom"
    assert bundle["plan"]["goals"]["calorie_goal"] == 2100
    # The settings surface still serves the manual value.
    assert client.get(
        "/api/v1/me/settings", headers=alice
    ).json()["goals"]["calorie_goal"] == 2100

    # A plan update without targets recomputes and restores calculated source.
    reset = client.put(PROFILE_URL, headers=alice, json=ONBOARD)
    assert reset.status_code == 200
    assert reset.json()["plan"]["source"] == "calculated"
    assert reset.json()["plan"]["goals"] == WORKED_GOALS


# ---------------------------------------------------------------------------
# GET plan for every goals_source.
# ---------------------------------------------------------------------------

def test_get_plan_serves_custom_and_default_sources(client, alice):
    _complete(client, alice)
    assert client.get(PROFILE_URL, headers=alice).json()["plan"]["source"] == "calculated"

    client.put(
        PROFILE_URL, headers=alice,
        json=onboard(targets={"calorie_goal": 1800, "protein_goal": 140}),
    )
    custom = client.get(PROFILE_URL, headers=alice).json()
    assert custom["plan"]["source"] == "custom"
    assert custom["plan"]["goals"]["calorie_goal"] == 1800
    assert custom["plan"]["goals"]["protein_goal"] == 140

    # A stored default source (e.g. a future reset that keeps the profile, or
    # an operator restoring defaults) must still produce a plan object.
    with sync_conn() as conn:
        conn.execute(
            "UPDATE user_settings SET goals_source = 'default' WHERE user_id = %s",
            (user_id_of(conn, "alice"),),
        )
    default = client.get(PROFILE_URL, headers=alice).json()
    assert default["plan"] is not None
    assert default["plan"]["source"] == "default"


# ---------------------------------------------------------------------------
# Reset.
# ---------------------------------------------------------------------------

def test_reset_clears_profile_completion_and_goals_but_keeps_meals(client, alice):
    uid = None
    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
    seed_meals([sample_meal(meal_name="Keeper")], owner_id=uid)
    _complete(client, alice)

    r = client.post(RESET_URL, headers=alice)
    assert r.status_code == 204
    assert r.text == ""

    body = client.get(PROFILE_URL, headers=alice).json()
    assert body["onboarding"]["completed_at"] is None
    assert body["onboarding"]["version"] == 0
    assert body["onboarding"]["setup"] == "pending"
    assert body["profile"] is None
    assert body["plan"] is None

    with sync_conn() as conn:
        assert conn.execute(
            "SELECT 1 FROM user_profile WHERE user_id = %s", (uid,)
        ).fetchone() is None
        user = conn.execute(
            "SELECT onboarding_completed_at, onboarding_version FROM users"
            " WHERE id = %s", (uid,)
        ).fetchone()
        settings = conn.execute(
            "SELECT calorie_goal, protein_goal, carbs_goal, fat_goal, fiber_goal,"
            " sugar_goal, goals_source FROM user_settings WHERE user_id = %s",
            (uid,),
        ).fetchone()
        meals = conn.execute(
            "SELECT COUNT(*) AS c FROM meals WHERE user_id = %s", (uid,)
        ).fetchone()["c"]
    assert user["onboarding_completed_at"] is None
    assert user["onboarding_version"] == 0
    assert {field: settings[field] for field in plan.GOAL_FIELDS} == DEFAULT_GOALS
    assert settings["goals_source"] == "default"
    assert meals == 1

    # Idempotent: a second reset is still a 204 no-op.
    assert client.post(RESET_URL, headers=alice).status_code == 204


def test_reset_before_onboarding_is_a_noop(client, alice):
    assert client.post(RESET_URL, headers=alice).status_code == 204
    body = client.get(PROFILE_URL, headers=alice).json()
    assert body["profile"] is None


# ---------------------------------------------------------------------------
# Validation — the same rules for completion, update and preview.
# ---------------------------------------------------------------------------

BAD_BODIES = [
    {"height_cm": 119},
    {"height_cm": 231},
    {"weight_kg": 29},
    {"weight_kg": 301},
    {"age": 12},
    {"age": 101},
    {"goal_type": "recomp"},
    {"sex": "male", "safety_flags": ["pregnancy_breastfeeding"]},
    # goal-weight BMI below 18.5
    {"weight_kg": 60, "height_cm": 170, "goal_weight_kg": 50},
    # goal BMI 18.4 exactly (59.6 kg / 1.80 m^2 = 18.395)
    {"height_cm": 180, "goal_weight_kg": 59.6},
    # wrong direction
    {"goal_type": "lose", "goal_weight_kg": 75},
    {"goal_type": "gain", "goal_weight_kg": 65},
    # pace presets
    {"goal_rate_kg_per_week": 0.3},
    {"goal_type": "gain", "goal_weight_kg": 75, "goal_rate_kg_per_week": 0.75},
    # maintain may not carry goal fields
    {"goal_type": "maintain"},
    # current BMI below 18.5 with a lose goal
    {"weight_kg": 45, "height_cm": 175, "goal_weight_kg": 44},
]


@pytest.mark.parametrize("overrides", BAD_BODIES)
def test_invalid_completion_bodies_are_clean_422s(client, alice, overrides):
    r = client.post(COMPLETE_URL, headers=alice, json=onboard(**overrides))
    assert r.status_code == 422, (overrides, r.text[:300])
    err = r.json()["error"]
    assert err["message"]
    assert isinstance(err["details"], dict)
    for forbidden in ("Traceback", "psycopg", "INSERT INTO", "user_profile"):
        assert forbidden not in r.text
    # Nothing was persisted by the rejected body.
    assert client.get(PROFILE_URL, headers=alice).json()["profile"] is None


@pytest.mark.parametrize("overrides", BAD_BODIES)
def test_invalid_preview_bodies_are_rejected_identically(client, alice, overrides):
    r = client.post(PREVIEW_URL, headers=alice, json=onboard(**overrides))
    assert r.status_code == 422, (overrides, r.text[:300])


def test_custom_targets_while_flagged_is_its_own_422_code(client, alice):
    r = client.post(
        COMPLETE_URL, headers=alice,
        json=onboard(
            safety_flags=["eating_disorder_history"],
            goal_weight_kg=None,
            goal_rate_kg_per_week=None,
            targets={"calorie_goal": 1800},
        ),
    )
    assert r.status_code == 422
    assert r.json()["error"]["code"] == "safety_override_custom_targets"


# ---------------------------------------------------------------------------
# Preview.
# ---------------------------------------------------------------------------

def test_preview_returns_the_plan_without_writing(client, alice):
    r = client.post(PREVIEW_URL, headers=alice, json=ONBOARD)
    assert r.status_code == 200
    body = r.json()
    assert set(body) == {"profile", "plan"}
    assert body["plan"]["source"] == "calculated"
    assert body["plan"]["goals"] == WORKED_GOALS
    assert body["profile"]["plan_mode"] == "lose"

    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        user = conn.execute(
            "SELECT onboarding_completed_at, onboarding_version FROM users"
            " WHERE id = %s", (uid,)
        ).fetchone()
        profile_count = conn.execute(
            "SELECT COUNT(*) AS c FROM user_profile WHERE user_id = %s", (uid,)
        ).fetchone()["c"]
        settings = conn.execute(
            "SELECT goals_source FROM user_settings WHERE user_id = %s", (uid,)
        ).fetchone()
    assert user["onboarding_completed_at"] is None
    assert user["onboarding_version"] == 0
    assert profile_count == 0
    assert settings["goals_source"] == "default"


def test_preview_works_for_an_already_onboarded_account_without_writing(client, alice):
    completed = _complete(client, alice)
    r = client.post(PREVIEW_URL, headers=alice, json=onboard(weight_kg=70))
    assert r.status_code == 200
    assert r.json()["profile"]["weight_kg"] == 70
    assert client.get(PROFILE_URL, headers=alice).json()["onboarding"] == (
        completed["onboarding"]
    )


def test_preview_accepts_custom_targets_and_marks_source_custom(client, alice):
    r = client.post(
        PREVIEW_URL, headers=alice,
        json=onboard(targets={"calorie_goal": 1800, "protein_goal": 140}),
    )
    assert r.status_code == 200
    body = r.json()
    assert body["plan"]["source"] == "custom"
    assert body["plan"]["goals"]["calorie_goal"] == 1800
    assert body["plan"]["goals"]["protein_goal"] == 140
    # Missing target fields are filled from the calculated plan.
    assert body["plan"]["goals"]["carbs_goal"] == WORKED_GOALS["carbs_goal"]
    assert body["plan"]["goals"]["fat_goal"] == WORKED_GOALS["fat_goal"]


def test_empty_targets_remain_calculated(client, alice):
    preview = client.post(PREVIEW_URL, headers=alice, json=onboard(targets={}))
    assert preview.status_code == 200
    assert preview.json()["plan"]["source"] == "calculated"
    assert preview.json()["plan"]["goals"] == WORKED_GOALS

    # An empty target patch is not a custom-target conflict with an override.
    overridden = client.post(
        PREVIEW_URL, headers=alice,
        json=onboard(
            goal_type="lose",
            goal_weight_kg=None,
            goal_rate_kg_per_week=None,
            safety_flags=["eating_disorder_history"],
            targets={},
        ),
    )
    assert overridden.status_code == 200, overridden.text
    assert overridden.json()["plan"]["source"] == "calculated"

    completed = client.post(COMPLETE_URL, headers=alice, json=onboard(targets={}))
    assert completed.status_code == 200
    assert completed.json()["plan"]["source"] == "calculated"
    with sync_conn() as conn:
        source = conn.execute(
            "SELECT goals_source FROM user_settings WHERE user_id = %s",
            (user_id_of(conn, "alice"),),
        ).fetchone()["goals_source"]
    assert source == "calculated"


# ---------------------------------------------------------------------------
# Admin setup status — account metadata only.
# ---------------------------------------------------------------------------

def test_admin_list_shows_pending_done_and_legacy_without_profile_fields(client, auth):
    create_user("pendinguser", "pending-pass-1")
    create_user("doneuser", "doneuser-pass-1")
    legacy_id = create_user("legacyuser", "legacy-pass-123")
    with sync_conn() as conn:
        conn.execute(
            "UPDATE users SET onboarding_completed_at = now(),"
            " onboarding_version = 0 WHERE id = %s",
            (legacy_id,),
        )
    done_headers = login_headers(client, "doneuser", "doneuser-pass-1")
    grant_health_consent(client, done_headers)
    _complete(client, done_headers)

    r = client.get("/api/v1/admin/users?limit=100", headers=auth)
    assert r.status_code == 200
    items = {item["username"]: item for item in r.json()["items"]}
    assert items["pendinguser"]["setup"] == "pending"
    assert items["doneuser"]["setup"] == "done"
    assert items["legacyuser"]["setup"] == "legacy"

    # The admin surface still exposes no profile fields.
    for forbidden in (
        "safety_flags", "height_cm", "weight_kg", "goal_weight_kg",
        "plan_mode", "birth_year", "eating_disorder_history",
        "pregnancy_breastfeeding",
    ):
        assert forbidden not in r.text, forbidden


def test_no_admin_profile_route_and_own_surface_only(client, alice, bob, auth):
    _complete(client, alice)
    alice_body = client.get(PROFILE_URL, headers=alice).json()
    bob_body = client.get(PROFILE_URL, headers=bob).json()
    assert alice_body["onboarding"]["setup"] == "done"
    assert bob_body["onboarding"]["setup"] == "pending"
    assert bob_body["profile"] is None

    with sync_conn() as conn:
        alice_id = user_id_of(conn, "alice")
    for path in (
        f"/api/v1/admin/users/{alice_id}/profile",
        f"/api/v1/users/{alice_id}/profile",
        f"/api/v1/me/profile/{alice_id}",
    ):
        assert client.get(path, headers=bob).status_code == 404, path
        assert client.get(path, headers=auth).status_code == 404, path

    spec = client.app.openapi()
    assert not any(
        path.startswith("/api/v1/admin") and "profile" in path
        for path in spec["paths"]
    )
