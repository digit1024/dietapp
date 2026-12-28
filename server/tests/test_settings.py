"""B3: the user's own settings surface — GET/PUT /api/v1/me/settings.

Covers, per requirement:

* defaults for a brand-new account and lazy creation when the row is somehow
  missing (never a 500, never a 404),
* persistence + round-trip and the documented merge semantics: a partial PUT
  never clobbers the other section, preferences merge key-by-key, a no-op PUT
  does not bump updated_at,
* validation: goal bounds, preference enums/allowlist, wrong types, explicit
  nulls — all clean 422s in the standard envelope, nothing stored, no leak of
  DB internals,
* tenancy: no route can address another user's settings (404 probes), writes
  touch only the caller's row, the admin's own settings work normally, and
  every account-creation path (bootstrap admin, admin API, CLI, registration)
  ends with working settings,
* the model/domain preference vocabularies agree (the pin that keeps the
  double allowlist honest),
* concurrency: racing PUTs and racing first-reads neither corrupt nor 500.
"""

import asyncio
import importlib.util
import pathlib
import re
import sys
import typing

import httpx
import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    create_user,
    login_headers,
    reset_db,
    strict_json,
    sync_conn,
    user_id_of,
)

from app import runtime_flags, user_settings
from app.deps import reset_rate_limits
from app.main import app
from app.models import PreferencesIn

ALICE_PASS = "alice-pass-123"

# The wire image of user_settings.DEFAULT_GOALS / DEFAULT_PREFERENCES, written
# out literally so a silent default change breaks these tests loudly.
DEFAULT_GOALS_WIRE = {
    "calorie_goal": 2000,
    "protein_goal": 150,
    "carbs_goal": 200,
    "fat_goal": 65,
    "fiber_goal": 28,
    "sugar_goal": 50,
}
DEFAULT_PREFS_WIRE = {
    "language": "en",
    "theme_mode": "system",
    "units": "metric",
    "week_start_day": 1,
    "color_theme": "garden",
    "pure_black": False,
}

SETTINGS = "/api/v1/me/settings"


@pytest.fixture
def alice(client):
    create_user("alice", ALICE_PASS)
    return login_headers(client, "alice", ALICE_PASS)


@pytest.fixture
def bob(client):
    create_user("bob", "bob-pass-1234")
    return login_headers(client, "bob", "bob-pass-1234")


# ---------------------------------------------------------------------------
# Defaults and lazy creation.
# ---------------------------------------------------------------------------

def test_settings_require_auth(client):
    assert client.get(SETTINGS).status_code == 401
    r = client.put(SETTINGS, json={"goals": {"calorie_goal": 2000}})
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "unauthorized"


def test_new_user_gets_server_defaults(client, alice):
    r = client.get(SETTINGS, headers=alice)
    assert r.status_code == 200
    body = r.json()
    assert set(body) == {"goals", "preferences", "updated_at"}
    assert body["goals"] == DEFAULT_GOALS_WIRE
    assert body["preferences"] == DEFAULT_PREFS_WIRE
    # The wire shape never carries the owning user id.
    assert "user_id" not in r.text


def test_missing_row_is_lazily_created_not_500(client, alice):
    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        conn.execute("DELETE FROM user_settings WHERE user_id = %s", (uid,))
    r = client.get(SETTINGS, headers=alice)
    assert r.status_code == 200
    assert r.json()["goals"] == DEFAULT_GOALS_WIRE
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT user_id FROM user_settings WHERE user_id = %s", (uid,)
        ).fetchone() is not None


def test_put_also_lazily_creates_a_missing_row(client, alice):
    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        conn.execute("DELETE FROM user_settings WHERE user_id = %s", (uid,))
    r = client.put(SETTINGS, headers=alice, json={"goals": {"calorie_goal": 2100}})
    assert r.status_code == 200
    assert r.json()["goals"]["calorie_goal"] == 2100
    with sync_conn() as conn:
        assert conn.execute(
            "SELECT calorie_goal FROM user_settings WHERE user_id = %s", (uid,)
        ).fetchone()["calorie_goal"] == 2100


def test_corrupt_preferences_column_degrades_to_defaults(client, alice):
    # Only direct DB access can put a non-object into the JSONB column; the
    # reader must shrug and serve defaults rather than fail.
    with sync_conn() as conn:
        uid = user_id_of(conn, "alice")
        conn.execute(
            "UPDATE user_settings SET preferences = '\"not-an-object\"'::jsonb"
            " WHERE user_id = %s",
            (uid,),
        )
    r = client.get(SETTINGS, headers=alice)
    assert r.status_code == 200
    assert r.json()["preferences"] == DEFAULT_PREFS_WIRE


# ---------------------------------------------------------------------------
# Round-trip and merge semantics.
# ---------------------------------------------------------------------------

def test_put_persists_and_round_trips(client, alice):
    r = client.put(
        SETTINGS, headers=alice,
        json={"goals": {"calorie_goal": 2400, "fat_goal": 70.5}},
    )
    assert r.status_code == 200
    body = r.json()
    assert body["goals"]["calorie_goal"] == 2400
    assert body["goals"]["fat_goal"] == 70.5
    # Field-level merge inside the goals section: omitted fields keep their
    # (default) value rather than being reset.
    assert body["goals"]["protein_goal"] == 150
    assert body["goals"]["carbs_goal"] == 200

    again = client.get(SETTINGS, headers=alice).json()
    assert again["goals"] == body["goals"]
    # Actually stored, not just echoed:
    with sync_conn() as conn:
        row = conn.execute(
            "SELECT calorie_goal, fat_goal FROM user_settings WHERE user_id = %s",
            (user_id_of(conn, "alice"),),
        ).fetchone()
    assert row["calorie_goal"] == 2400
    assert row["fat_goal"] == 70.5


def test_goals_only_put_does_not_touch_preferences(client, alice):
    client.put(
        SETTINGS, headers=alice,
        json={"preferences": {"theme_mode": "dark", "language": "pl"}},
    )
    r = client.put(SETTINGS, headers=alice, json={"goals": {"calorie_goal": 1800}})
    assert r.status_code == 200
    prefs = r.json()["preferences"]
    assert prefs["theme_mode"] == "dark"
    assert prefs["language"] == "pl"


def test_preferences_only_put_does_not_touch_goals(client, alice):
    client.put(SETTINGS, headers=alice, json={"goals": {"calorie_goal": 1800}})
    r = client.put(SETTINGS, headers=alice, json={"preferences": {"units": "imperial"}})
    assert r.status_code == 200
    assert r.json()["goals"]["calorie_goal"] == 1800


def test_colour_theme_is_stored_and_the_app_offers_the_same_names(client, alice):
    r = client.put(SETTINGS, headers=alice,
                   json={"preferences": {"color_theme": "ember", "pure_black": True}})
    assert r.status_code == 200
    r = client.put(SETTINGS, headers=alice, json={"preferences": {"theme_mode": "dark"}})
    prefs = client.get(SETTINGS, headers=alice).json()["preferences"]
    assert prefs == r.json()["preferences"]
    assert (prefs["color_theme"], prefs["pure_black"]) == ("ember", True)

    source = pathlib.Path(__file__).parents[2] / "app/lib/core/theme/color_theme.dart"
    names = re.findall(r"^  (\w+)\('\w+', Color\(", source.read_text(), re.M)
    assert tuple(names) == user_settings.PREFERENCE_ENUMS["color_theme"]


def test_preferences_merge_key_by_key(client, alice):
    client.put(SETTINGS, headers=alice, json={"preferences": {"theme_mode": "dark"}})
    r = client.put(SETTINGS, headers=alice, json={"preferences": {"units": "imperial"}})
    assert r.status_code == 200
    assert r.json()["preferences"] == {
        **DEFAULT_PREFS_WIRE, "theme_mode": "dark", "units": "imperial",
    }


def test_preference_overwrite_replaces_the_old_value(client, alice):
    client.put(SETTINGS, headers=alice, json={"preferences": {"theme_mode": "dark"}})
    r = client.put(SETTINGS, headers=alice, json={"preferences": {"theme_mode": "light"}})
    assert r.json()["preferences"]["theme_mode"] == "light"


def test_empty_put_is_a_noop_that_does_not_bump_updated_at(client, alice):
    before = client.get(SETTINGS, headers=alice).json()
    r = client.put(SETTINGS, headers=alice, json={})
    assert r.status_code == 200
    after = r.json()
    assert after["goals"] == before["goals"]
    assert after["preferences"] == before["preferences"]
    assert after["updated_at"] == before["updated_at"]


def test_successful_put_bumps_updated_at(client, alice):
    client.get(SETTINGS, headers=alice)  # make sure the row exists
    with sync_conn() as conn:
        # Force a strictly older timestamp so the assertion cannot pass by
        # landing inside the same second.
        conn.execute(
            "UPDATE user_settings SET updated_at = now() - interval '1 hour'"
            " WHERE user_id = %s",
            (user_id_of(conn, "alice"),),
        )
    stale = client.get(SETTINGS, headers=alice).json()["updated_at"]
    # Reads must not bump it, however often they run.
    assert client.get(SETTINGS, headers=alice).json()["updated_at"] == stale
    r = client.put(SETTINGS, headers=alice, json={"goals": {"calorie_goal": 2001}})
    assert r.json()["updated_at"] > stale


# ---------------------------------------------------------------------------
# Validation — clean 4xx in the standard envelope, nothing stored, no leaks.
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("payload", [
    # negative / zero goals
    {"goals": {"calorie_goal": -1}},
    {"goals": {"calorie_goal": 0}},
    {"goals": {"protein_goal": -0.5}},
    {"goals": {"fat_goal": -80}},
    # absurd goals (outside the documented bounds)
    {"goals": {"calorie_goal": 499}},
    {"goals": {"calorie_goal": 10001}},
    {"goals": {"calorie_goal": 1e9}},
    {"goals": {"protein_goal": 1001}},
    {"goals": {"carbs_goal": 5000}},
    {"goals": {"fat_goal": 12345}},
    {"goals": {"fiber_goal": 201}},
    {"goals": {"sugar_goal": 501}},
    # wrong types
    {"goals": {"calorie_goal": "lots"}},
    {"goals": {"protein_goal": []}},
    {"goals": 5},
    {"preferences": []},
    {"preferences": {"week_start_day": "monday"}},
    # explicit nulls (omission is the only "leave unchanged") — at BOTH levels:
    # a null section is as meaningless as a null field inside one
    {"goals": None},
    {"preferences": None},
    {"goals": None, "preferences": None},
    {"goals": {"calorie_goal": None}},
    {"preferences": {"theme_mode": None}},
    # unknown keys — rejected, never ignored into the JSONB sink
    {"goals": {"step_goal": 10000}},
    {"preferences": {"screen_brightness": 5}},
    {"preferences": {"nested": {"a": 1}}},
    {"recipes": {}},
    # bad enum values
    {"preferences": {"theme_mode": "midnight"}},
    {"preferences": {"language": "de"}},
    {"preferences": {"units": "cubic"}},
    {"preferences": {"color_theme": "sunset"}},
    {"preferences": {"color_theme": None}},
    {"preferences": {"pure_black": "yes"}},
    {"preferences": {"pure_black": 1}},
    # week_start_day outside ISO 1..7
    {"preferences": {"week_start_day": 0}},
    {"preferences": {"week_start_day": 8}},
])
def test_invalid_payloads_are_clean_422s(client, alice, payload):
    r = client.put(SETTINGS, headers=alice, json=payload)
    assert r.status_code == 422
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert err["message"]
    assert isinstance(err["details"], dict) and err["details"]
    # No DB internals, no stack traces.
    for forbidden in ("psycopg", "Traceback", "syntax error", "INSERT INTO", "jsonb"):
        assert forbidden not in r.text


def test_rejected_payloads_store_nothing(client, alice):
    for payload in (
        {"goals": {"calorie_goal": -5}},
        {"preferences": {"theme_mode": "midnight"}},
        {"preferences": {"whatever": 1}},
    ):
        assert client.put(SETTINGS, headers=alice, json=payload).status_code == 422
    body = client.get(SETTINGS, headers=alice).json()
    assert body["goals"] == DEFAULT_GOALS_WIRE
    assert body["preferences"] == DEFAULT_PREFS_WIRE


@pytest.mark.parametrize("payload", [{"goals": None}, {"preferences": None},
                                     {"goals": None, "preferences": None}])
def test_top_level_null_section_is_a_422(client, alice, payload):
    """"Leave unchanged" is OMISSION at every level (docs/STACK.md §4).

    GoalsIn and PreferencesIn already rejected an explicit null for their own
    fields; SettingsUpdateIn is the third model in the same contract and must
    agree with its siblings rather than quietly treating null as "not sent".
    """
    # Store something first, so a regression that treats null as "clear it"
    # would be visible and not merely a no-op on a default row.
    assert client.put(
        SETTINGS, headers=alice,
        json={"goals": {"calorie_goal": 2500}, "preferences": {"theme_mode": "dark"}},
    ).status_code == 200

    r = client.put(SETTINGS, headers=alice, json=payload)
    assert r.status_code == 422, (payload, r.text[:200])
    err = strict_json(r.text)["error"]
    assert err["code"] == "validation_error"
    assert isinstance(err["details"], dict) and err["details"]
    # One model-level error naming an offending section, so a client can tell
    # what to omit (like GoalsIn/PreferencesIn, the validator stops at the
    # first null rather than reporting every one).
    errors = err["details"]["errors"]
    assert len(errors) == 1, errors
    assert errors[0]["loc"] == ["body"]
    assert "must not be null" in errors[0]["msg"]
    assert any(key in errors[0]["msg"] for key in payload), (payload, errors)

    # Nothing was clobbered by the rejected write.
    body = client.get(SETTINGS, headers=alice).json()
    assert body["goals"]["calorie_goal"] == 2500
    assert body["preferences"]["theme_mode"] == "dark"


@pytest.mark.parametrize("literal", ["Infinity", "-Infinity", "NaN", "1e400"])
def test_non_finite_goal_is_a_clean_422(client, alice, literal):
    """A rejected value must still produce a parseable body.

    The 422 handler echoes the offending input back, and Starlette renders
    response bodies with json.dumps(allow_nan=False) — so before the echoed
    detail was sanitised, correctly rejecting a non-finite goal crashed the
    handler itself and answered a bare 500.
    """
    r = client.put(
        SETTINGS,
        content=('{"goals":{"calorie_goal":' + literal + "}}").encode(),
        headers={**alice, "Content-Type": "application/json"},
    )
    assert r.status_code == 422, (literal, r.status_code, r.text[:200])
    err = strict_json(r.text)["error"]  # raises on a bare NaN/Infinity token
    assert err["code"] == "validation_error"
    assert err["details"]["errors"][0]["loc"] == ["body", "goals", "calorie_goal"]
    assert err["details"]["errors"][0]["type"] == "finite_number"
    for forbidden in ("Traceback", "jsonable_encoder", "ValueError", "main.py"):
        assert forbidden not in r.text

    # The stored goal is untouched and the surface still works.
    body = client.get(SETTINGS, headers=alice).json()
    assert body["goals"] == DEFAULT_GOALS_WIRE
    assert client.put(
        SETTINGS, headers=alice, json={"goals": {"calorie_goal": 2000}}
    ).status_code == 200


def test_boundary_values_are_accepted(client, alice):
    # The bounds must not reject a legitimate (if extreme) user.
    r = client.put(
        SETTINGS, headers=alice,
        json={"goals": {"calorie_goal": 500, "protein_goal": 1000, "fiber_goal": 200,
                        "sugar_goal": 500}},
    )
    assert r.status_code == 200
    r = client.put(SETTINGS, headers=alice, json={"goals": {"calorie_goal": 10000}})
    assert r.status_code == 200
    assert r.json()["goals"]["calorie_goal"] == 10000
    r = client.put(SETTINGS, headers=alice, json={"preferences": {"week_start_day": 7}})
    assert r.status_code == 200
    assert r.json()["preferences"]["week_start_day"] == 7


def test_model_and_domain_preference_vocabularies_agree():
    """models.PreferencesIn (HTTP boundary) and user_settings (storage gate)
    must accept exactly the same keys and values — pinned so extending the
    allowlist is one deliberate commit touching both."""
    fields = PreferencesIn.model_fields
    assert set(fields) == (
        set(user_settings.PREFERENCE_ENUMS)
        | set(user_settings.PREFERENCE_INT_RANGES)
        | set(user_settings.PREFERENCE_BOOLS)
    )
    for key, allowed in user_settings.PREFERENCE_ENUMS.items():
        # Optional[Literal[...]] -> (Literal[...], NoneType)
        literal = typing.get_args(fields[key].annotation)[0]
        assert set(typing.get_args(literal)) == set(allowed), key
    assert set(user_settings.DEFAULT_PREFERENCES) == set(fields)
    assert set(user_settings.DEFAULT_GOALS) == set(user_settings.GOAL_FIELDS)


# ---------------------------------------------------------------------------
# Tenancy: settings are the user's OWN surface; nothing addresses anyone else.
# ---------------------------------------------------------------------------

def test_no_route_addresses_another_users_settings(client, alice, bob):
    with sync_conn() as conn:
        bob_id = user_id_of(conn, "bob")
    templates = (
        "/api/v1/settings",
        "/api/v1/users/{uid}/settings",
        "/api/v1/me/settings/{uid}",
        "/api/v1/admin/users/{uid}/settings",
        "/api/v1/settings/{uid}",
    )
    for template in templates:
        path = template.format(uid=bob_id)
        for headers in (alice, bob):
            r = client.get(path, headers=headers)
            assert r.status_code == 404, f"GET {path}"
            assert "calorie_goal" not in r.text
            probe = client.put(
                path, headers=headers, json={"goals": {"calorie_goal": 501}}
            )
            # Never 403 and never a success: the resource does not exist.
            # 404 is the answer for path-shaped holes; 405 is Starlette's
            # pre-existing app-wide answer when a non-GET method hits the
            # SPA catch-all for an unknown /api path (main.py) — both prove
            # no foreign settings are addressable, and neither leaks data.
            assert probe.status_code in (404, 405), f"PUT {path}"
            assert "calorie_goal" not in probe.text


def test_writes_never_cross_tenants(client, alice, bob):
    r = client.put(
        SETTINGS, headers=alice,
        json={"goals": {"calorie_goal": 4321}, "preferences": {"theme_mode": "dark"}},
    )
    assert r.status_code == 200
    body = client.get(SETTINGS, headers=bob).json()
    assert body["goals"] == DEFAULT_GOALS_WIRE
    assert body["preferences"] == DEFAULT_PREFS_WIRE
    with sync_conn() as conn:
        alice_id = user_id_of(conn, "alice")
        touched = conn.execute(
            "SELECT user_id FROM user_settings WHERE calorie_goal IS NOT NULL"
        ).fetchall()
    assert [row["user_id"] for row in touched] == [alice_id]


def test_admin_own_settings_work_and_stay_their_own(client, auth, alice):
    # Alice marks her settings distinctively; the admin's own surface must
    # work normally and never show them.
    client.put(SETTINGS, headers=alice, json={"goals": {"calorie_goal": 4321}})

    got = client.get(SETTINGS, headers=auth)
    assert got.status_code == 200
    assert got.json()["goals"] == DEFAULT_GOALS_WIRE
    assert "4321" not in got.text

    own = client.put(SETTINGS, headers=auth, json={"goals": {"calorie_goal": 2600}})
    assert own.status_code == 200
    assert own.json()["goals"]["calorie_goal"] == 2600
    # The admin's save touched only the admin's row.
    assert client.get(SETTINGS, headers=alice).json()["goals"]["calorie_goal"] == 4321


def test_admin_user_list_still_exposes_no_settings(client, auth, alice):
    client.put(SETTINGS, headers=alice, json={"preferences": {"language": "pl"}})
    r = client.get("/api/v1/admin/users", headers=auth)
    assert r.status_code == 200
    for forbidden in ("preferences", "language", "calorie_goal", "theme_mode"):
        assert forbidden not in r.text


# ---------------------------------------------------------------------------
# Every account-creation path ends with working settings.
# ---------------------------------------------------------------------------

def test_bootstrap_admin_has_working_settings(client, auth):
    r = client.get(SETTINGS, headers=auth)
    assert r.status_code == 200
    assert r.json()["goals"] == DEFAULT_GOALS_WIRE


def test_admin_created_user_has_working_settings(client, auth):
    r = client.post(
        "/api/v1/admin/users", headers=auth,
        json={"username": "created1", "password": "created-pass-1"},
    )
    assert r.status_code == 201
    headers = login_headers(client, "created1", "created-pass-1")
    got = client.get(SETTINGS, headers=headers)
    assert got.status_code == 200
    assert got.json()["goals"] == DEFAULT_GOALS_WIRE
    saved = client.put(SETTINGS, headers=headers, json={"goals": {"calorie_goal": 2100}})
    assert saved.status_code == 200
    assert saved.json()["goals"]["calorie_goal"] == 2100


SCRIPT = pathlib.Path(__file__).resolve().parents[2] / "scripts" / "manage_users.py"


@pytest.fixture
def cli():
    spec = importlib.util.spec_from_file_location("manage_users", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    sys.modules["manage_users"] = module
    spec.loader.exec_module(module)
    yield module
    sys.modules.pop("manage_users", None)


@pytest.fixture
def feed_password(monkeypatch):
    def _feed(*answers: str):
        it = iter(answers)
        monkeypatch.setattr("getpass.getpass", lambda prompt="": next(it))

    return _feed


def test_cli_created_user_has_working_settings(client, cli, feed_password):
    feed_password("cli-pass-123", "cli-pass-123")
    assert cli.main(["create", "cliuser"]) == 0
    headers = login_headers(client, "cliuser", "cli-pass-123")
    got = client.get(SETTINGS, headers=headers)
    assert got.status_code == 200
    assert got.json()["goals"] == DEFAULT_GOALS_WIRE
    assert client.put(
        SETTINGS, headers=headers, json={"goals": {"protein_goal": 120}}
    ).status_code == 200


def test_registered_pending_then_approved_user_has_working_settings(
    client, auth, monkeypatch
):
    # Registration is gated by the runtime switch (the env value is only the
    # startup seed); setting the in-process override creates the route.
    monkeypatch.setitem(
        runtime_flags._overrides, runtime_flags.REGISTRATION_ENABLED, True
    )
    r = client.post(
        "/api/v1/register", json={"username": "signup1", "password": "signup-pass-1"}
    )
    assert r.status_code == 201
    assert r.json()["status"] == "pending"
    approve = client.post(f"/api/v1/admin/users/{r.json()['id']}/approve", headers=auth)
    assert approve.status_code == 200

    headers = login_headers(client, "signup1", "signup-pass-1")
    got = client.get(SETTINGS, headers=headers)
    assert got.status_code == 200
    assert got.json()["goals"] == DEFAULT_GOALS_WIRE


# ---------------------------------------------------------------------------
# Concurrency — real parallel ASGI requests (see test_concurrency.py for why
# TestClient cannot express this).
# ---------------------------------------------------------------------------

@pytest.fixture
async def aclient():
    reset_rate_limits()
    reset_db()
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


async def _auth_headers(aclient, username=ADMIN_USER, password=ADMIN_PASSWORD) -> dict:
    r = await aclient.post(
        "/api/v1/login", json={"username": username, "password": password}
    )
    assert r.status_code == 200, r.text
    return {"Authorization": "Bearer " + r.json()["access_token"]}


@pytest.mark.anyio
async def test_concurrent_puts_from_one_user_never_corrupt(aclient):
    headers = await _auth_headers(aclient)

    async def put_goals(i: int):
        return await aclient.put(
            SETTINGS, headers=headers, json={"goals": {"calorie_goal": 2000 + i}}
        )

    async def put_prefs(i: int):
        return await aclient.put(
            SETTINGS, headers=headers,
            json={"preferences": {"week_start_day": (i % 7) + 1}},
        )

    responses = await asyncio.gather(
        *(put_goals(i) for i in range(4)), *(put_prefs(i) for i in range(4))
    )
    assert [r.status_code for r in responses] == [200] * 8

    final = (await aclient.get(SETTINGS, headers=headers)).json()
    # One coherent merge: a goals value from a goals writer, a preferences
    # value from a preferences writer, and every default key still present —
    # the `||` merge never dropped or half-applied a document.
    assert final["goals"]["calorie_goal"] in {2000, 2001, 2002, 2003}
    assert final["preferences"]["week_start_day"] in set(range(1, 8))
    assert set(final["preferences"]) == set(DEFAULT_PREFS_WIRE)
    assert set(final["goals"]) == set(DEFAULT_GOALS_WIRE)


@pytest.mark.anyio
async def test_concurrent_first_reads_create_exactly_one_row(aclient):
    headers = await _auth_headers(aclient)
    with sync_conn() as conn:
        uid = user_id_of(conn, ADMIN_USER)
        conn.execute("DELETE FROM user_settings WHERE user_id = %s", (uid,))

    responses = await asyncio.gather(
        *(aclient.get(SETTINGS, headers=headers) for _ in range(6))
    )
    assert [r.status_code for r in responses] == [200] * 6
    assert all(r.json()["goals"] == DEFAULT_GOALS_WIRE for r in responses)
    with sync_conn() as conn:
        count = conn.execute(
            "SELECT COUNT(*) AS c FROM user_settings WHERE user_id = %s", (uid,)
        ).fetchone()["c"]
    assert count == 1


@pytest.mark.anyio
async def test_concurrent_read_and_write_on_a_missing_row(aclient):
    headers = await _auth_headers(aclient)
    with sync_conn() as conn:
        conn.execute(
            "DELETE FROM user_settings WHERE user_id = %s", (user_id_of(conn, ADMIN_USER),)
        )
    responses = await asyncio.gather(
        aclient.get(SETTINGS, headers=headers),
        aclient.put(SETTINGS, headers=headers, json={"goals": {"calorie_goal": 2750}}),
        aclient.get(SETTINGS, headers=headers),
    )
    assert [r.status_code for r in responses] == [200, 200, 200]
    final = (await aclient.get(SETTINGS, headers=headers)).json()
    # Whichever order they ran in, the write is either visible or the reads
    # predate it — but the row is coherent and the goals are one of the two.
    assert final["goals"]["calorie_goal"] in (2000, 2750)
