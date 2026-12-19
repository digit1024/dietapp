"""Request-model validation, and the error envelope it produces.

Two layers are pinned here:

1. The pydantic models themselves (unit level, no HTTP): formats, bounds, the
   camelCase alias, omission-vs-null, and the numeric wire types.
2. What a client actually receives when validation rejects it: a clean 422 in
   the standard envelope, and — for an unexpected server-side failure — a clean
   500 in the SAME envelope. No failure may escape as a bare
   `Internal Server Error` (docs/STACK.md §4: one envelope, everywhere).

The numeric coverage is deliberately STRUCTURAL: every float field of every
request model is walked and must reject non-finite values, and every integer
field must be bounded. A numeric column added later is therefore covered the
moment it is declared, without anyone remembering to add a test for it.
"""

import json
from typing import get_args

import pytest
from conftest import sample_meal, strict_json
from fastapi.testclient import TestClient
from pydantic import ValidationError
from pydantic.fields import FieldInfo

from app import aggregate as agg
from app import models
from app.main import app
from app.models import (
    ErrorDetail,
    GoalsIn,
    IngredientIn,
    LoginIn,
    MealCreate,
    MealUpdate,
    PreferencesIn,
    QuotaIn,
    CustomFoodIn,
    MealCreateV2,
    MealItemIn,
    MealPatch,
    TemplateCreate,
    TemplateUpdate,
    TokenOut,
)

MEALS = "/api/v1/meals"

# The JSON literals CPython's parser turns into non-finite floats. `1e400`
# overflows to Infinity, so it is the same value in a plausible disguise;
# these are byte-level bodies because `json.dumps` refuses to emit them.
NON_FINITE_LITERALS = ["NaN", "Infinity", "-Infinity", "1e400", "-1e400"]
NON_FINITE_VALUES = [float("nan"), float("inf"), float("-inf")]


def test_valid_complete_payload_passes():
    meal = MealCreate(**sample_meal(fiber=5, sugar=2, notes="lunch at desk"))
    assert meal.meal_name == "Test Meal"
    assert meal.fiber == 5
    assert meal.notes == "lunch at desk"


def test_minimal_payload_passes():
    meal = MealCreate(
        date="2024-01-15", time="10:00", meal_name="Protein Shake",
        quantity=250, unit="grams", calories=180,
    )
    assert meal.protein is None
    assert meal.notes is None


@pytest.mark.parametrize("missing", ["meal_name", "date", "time", "quantity", "unit", "calories"])
def test_missing_required_field_fails(missing):
    payload = sample_meal()
    del payload[missing]
    with pytest.raises(ValidationError):
        MealCreate(**payload)


def test_invalid_date_format_fails():
    with pytest.raises(ValidationError):
        MealCreate(**sample_meal(date="15-01-2024"))


def test_non_existent_date_fails():
    # Passes the YYYY-MM-DD regex but is not a real calendar date.
    with pytest.raises(ValidationError):
        MealCreate(**sample_meal(date="2024-02-30"))


def test_invalid_time_fails():
    for bad in ("24:00", "12:60", "1230", ""):
        with pytest.raises(ValidationError):
            MealCreate(**sample_meal(time=bad))


def test_single_digit_hour_is_accepted():
    assert MealCreate(**sample_meal(time="8:05")).time == "8:05"


def test_zero_values_for_optional_macros_are_accepted():
    meal = MealCreate(**sample_meal(protein=0, carbs=0, fat=0, fiber=0, sugar=0))
    assert (meal.protein, meal.carbs, meal.fat, meal.fiber, meal.sugar) == (0, 0, 0, 0, 0)


@pytest.mark.parametrize("field", ["quantity"])
def test_quantity_must_be_positive(field):
    for bad in (0, -1, -0.5):
        with pytest.raises(ValidationError):
            MealCreate(**sample_meal(**{field: bad}))


@pytest.mark.parametrize(
    "field", ["calories", "protein", "carbs", "fat", "fiber", "sugar"]
)
def test_macros_must_not_be_negative(field):
    with pytest.raises(ValidationError):
        MealCreate(**sample_meal(**{field: -1}))


def test_meal_numeric_type_has_a_non_negative_floor():
    """`MealNumeric` now carries `ge=0` as well as the storage ceiling, so a
    negative value is rejected by the wire type itself (on create AND update).
    1e10 is above the ceiling and equally rejected. The aggregate SQL keeps
    its negative clamp as defence-in-depth for rows stored before this bound."""
    for value in (-1, -0.5, -1e10, 1e10):
        with pytest.raises(ValidationError):
            MealCreate(**sample_meal(calories=value))
        with pytest.raises(ValidationError):
            MealUpdate(calories=value)
    # Zero and the documented ceiling remain valid.
    assert MealCreate(**sample_meal(calories=0)).calories == 0
    assert MealCreate(**sample_meal(calories=models.MEAL_NUMERIC_MAX)).calories == (
        models.MEAL_NUMERIC_MAX
    )


@pytest.mark.parametrize("field", ["meal_name", "unit"])
def test_blank_strings_are_rejected(field):
    for blank in ("", "   ", "\t\n"):
        with pytest.raises(ValidationError):
            MealCreate(**sample_meal(**{field: blank}))


@pytest.mark.parametrize("field", ["meal_name", "unit", "notes"])
def test_nul_bytes_are_rejected_on_meal_create_and_update(client, auth, field):
    """Postgres `text` cannot store a NUL, so it must die at the boundary (422)
    instead of reaching the driver and surfacing as a 500."""
    r = client.post(MEALS, headers=auth, json=sample_meal(**{field: "bad\x00value"}))
    assert r.status_code == 422, r.text
    err = r.json()["error"]
    assert err["code"] == "validation_error"
    assert any(e["loc"][-1] == field for e in err["details"]["errors"])
    assert client.get(MEALS, headers=auth).json()["total"] == 0

    created = client.post(MEALS, headers=auth, json=sample_meal()).json()
    r = client.put(
        f"{MEALS}/{created['id']}", headers=auth, json={field: "bad\x00value"}
    )
    assert r.status_code == 422, r.text
    assert r.json()["error"]["code"] == "validation_error"
    assert any(
        e["loc"][-1] == field for e in r.json()["error"]["details"]["errors"]
    )
    # The stored row is unchanged and still readable.
    after = client.get(f"{MEALS}/{created['id']}", headers=auth)
    assert after.status_code == 200
    assert after.json()["meal_name"] == sample_meal()["meal_name"]


def test_camel_case_meal_name_alias_is_accepted():
    payload = sample_meal()
    payload["mealName"] = payload.pop("meal_name")
    assert MealCreate(**payload).meal_name == "Test Meal"


def test_canonical_snake_case_name_is_accepted():
    assert MealCreate(**sample_meal()).meal_name == "Test Meal"


def test_serialisation_uses_canonical_snake_case():
    payload = sample_meal()
    payload["mealName"] = payload.pop("meal_name")
    dumped = MealCreate(**payload).model_dump()
    assert "meal_name" in dumped
    assert "mealName" not in dumped


def test_update_accepts_partial_payload():
    update = MealUpdate(calories=120)
    assert update.model_dump(exclude_unset=True) == {"calories": 120.0}


def test_update_accepts_camel_case_alias():
    update = MealUpdate.model_validate({"mealName": "Renamed"})
    assert update.model_dump(exclude_unset=True) == {"meal_name": "Renamed"}


def test_update_validates_supplied_fields():
    with pytest.raises(ValidationError):
        MealUpdate(date="not-a-date")
    with pytest.raises(ValidationError):
        MealUpdate(quantity=-1)
    with pytest.raises(ValidationError):
        MealUpdate(time="99:99")
    # P6a N1: quantity=0 and unit="" are the installed client's re-sent row
    # MODEL sentinels (meal.dart fromJson defaults on composite rows) — they
    # validate (the domain treats them as "omit → recompute mirrors from
    # items", aggregate.update_meal); whitespace junk units do not.
    assert MealUpdate(quantity=0).quantity == 0
    assert MealUpdate(unit="").unit == ""
    with pytest.raises(ValidationError):
        MealUpdate(unit="   ")


def test_update_rejects_explicit_null_for_required_columns():
    for field in ("date", "time", "meal_name", "quantity", "unit", "calories"):
        with pytest.raises(ValidationError):
            MealUpdate.model_validate({field: None})


def test_update_allows_explicit_null_for_nullable_columns():
    update = MealUpdate.model_validate({"notes": None, "protein": None})
    assert update.model_dump(exclude_unset=True) == {"notes": None, "protein": None}


def test_update_accepts_empty_payload():
    assert MealUpdate().model_dump(exclude_unset=True) == {}


def test_login_in_requires_both_fields():
    assert LoginIn(username="admin", password="x").username == "admin"
    with pytest.raises(ValidationError):
        LoginIn(username="admin")


def test_token_out_defaults():
    token = TokenOut(access_token="abc", expires_in=60, user={"username": "admin"})
    assert token.token_type == "bearer"
    assert token.model_dump() == {
        "access_token": "abc",
        "token_type": "bearer",
        "expires_in": 60,
        "user": {"username": "admin"},
    }


def test_error_detail_defaults_to_empty_details():
    assert ErrorDetail(code="x", message="y").details == {}
    # The shared default must not leak between instances.
    ErrorDetail(code="x", message="y").details["k"] = "v"
    assert ErrorDetail(code="x", message="y").details == {}


# ---------------------------------------------------------------------------
# Numeric fields: non-finite floats and unbounded integers.
#
# A NaN slips past every ordering comparison (`nan < 0` is False), gets
# committed by Postgres, and then makes json.dumps(allow_nan=False) fail on
# EVERY later read of the row — one request can permanently brick a whole
# domain for its owner. An int wider than its column is a
# NumericValueOutOfRange 500. Both must die at the pydantic boundary instead.
# ---------------------------------------------------------------------------

# Every request model that accepts a number from a client.
NUMERIC_REQUEST_MODELS = (
    MealCreate, MealUpdate, GoalsIn, PreferencesIn, QuotaIn,
    IngredientIn, TemplateCreate, TemplateUpdate,
    MealItemIn, MealCreateV2, MealPatch, CustomFoodIn,
)

# A minimal VALID body per model, so a rejection is unambiguously about the
# field under test and not about a missing required field.
VALID_BASE = {
    MealCreate: sample_meal(),
    MealUpdate: {},
    GoalsIn: {},
    PreferencesIn: {},
    QuotaIn: {"max_private_recipes": 1},
    IngredientIn: {"food_id": 1, "grams": 100},
    TemplateCreate: {
        "name": "Probe", "servings": 1,
        "ingredients": [{"food_id": 1, "grams": 100}],
    },
    TemplateUpdate: {},
    MealItemIn: {"grams": 100, "label": "Probe", "calories": 100},
    MealCreateV2: {
        "date": "2024-01-15",
        "items": [{"grams": 100, "label": "Probe", "calories": 100}],
    },
    MealPatch: {},
    CustomFoodIn: {"name": "Probe", "calories": 100},
}


def _mentions(annotation, target) -> bool:
    """Does `target` appear anywhere in this (possibly Optional[Annotated[...]])
    annotation? Uses only public typing introspection so it survives pydantic
    reorganising where it stores constraint metadata."""
    if annotation is target:
        return True
    return any(
        _mentions(arg, target)
        for arg in get_args(annotation)
        if not isinstance(arg, FieldInfo)
    )


def _numeric_fields(model, target) -> list[str]:
    return [
        name
        for name, field in model.model_fields.items()
        if _mentions(field.annotation, target)
    ]


def _rejected_locs(excinfo) -> set:
    return {err["loc"][-1] for err in excinfo.value.errors()}


def test_the_numeric_field_walk_finds_the_fields_it_should():
    """Guard the guard: if the introspection below silently stopped matching,
    the two structural tests would keep passing while covering nothing."""
    assert _numeric_fields(MealCreate, float) == [
        "quantity", "calories", "protein", "carbs", "fat", "fiber", "sugar",
    ]
    assert _numeric_fields(GoalsIn, float) == list(GoalsIn.model_fields)
    assert _numeric_fields(QuotaIn, int) == ["max_private_recipes"]
    assert _numeric_fields(PreferencesIn, int) == ["week_start_day"]
    assert _numeric_fields(MealCreate, int) == []
    assert _numeric_fields(IngredientIn, float) == ["grams"]
    assert _numeric_fields(IngredientIn, int) == ["food_id"]
    assert _numeric_fields(TemplateCreate, float) == ["servings"]


@pytest.mark.parametrize("model", NUMERIC_REQUEST_MODELS)
def test_every_float_field_rejects_non_finite_values(model):
    for field in _numeric_fields(model, float):
        for value in NON_FINITE_VALUES:
            with pytest.raises(ValidationError) as excinfo:
                model.model_validate({**VALID_BASE[model], field: value})
            assert field in _rejected_locs(excinfo), (model.__name__, field, value)


@pytest.mark.parametrize(
    "field", ["quantity", "calories", "protein", "carbs", "fat", "fiber", "sugar"]
)
def test_meal_numeric_fields_reject_absurd_magnitudes(field):
    """A finite-but-huge value overflows Postgres SUM(double precision), which
    would brick every later summary with a 500. The ceiling is far above any
    real meal, so it rejects absurdity without rejecting legitimate input."""
    at_cap = MealCreate(**sample_meal(**{field: models.MEAL_NUMERIC_MAX}))
    assert getattr(at_cap, field) == models.MEAL_NUMERIC_MAX
    with pytest.raises(ValidationError) as excinfo:
        MealCreate(**sample_meal(**{field: models.MEAL_NUMERIC_MAX * 10}))
    assert field in _rejected_locs(excinfo)
    # The same bound guards a partial update.
    with pytest.raises(ValidationError) as excinfo:
        MealUpdate(**{field: models.MEAL_NUMERIC_MAX * 10})
    assert field in _rejected_locs(excinfo)


@pytest.mark.parametrize("model", NUMERIC_REQUEST_MODELS)
def test_every_integer_field_is_bounded(model):
    # Far outside both int32 and int64, in both directions: an unbounded field
    # would accept these and hand the overflow to Postgres.
    for field in _numeric_fields(model, int):
        for value in (2**31, -(2**31) - 1, 2**63, -(2**63) - 1, 10**30):
            with pytest.raises(ValidationError) as excinfo:
                model.model_validate({**VALID_BASE[model], field: value})
            assert field in _rejected_locs(excinfo), (model.__name__, field, value)


@pytest.mark.parametrize("value", NON_FINITE_VALUES)
def test_legitimate_extremes_still_pass_while_non_finite_ones_do_not(value):
    # The guard must reject NaN/Infinity, not merely tighten the bounds: the
    # documented extremes still have to be accepted.
    assert MealCreate(**sample_meal(calories=0)).calories == 0
    # The documented ceiling, not an unbounded float: 1e6 is already absurd for
    # one meal but accepted, so legitimate data is never rejected.
    assert MealCreate(**sample_meal(calories=models.MEAL_NUMERIC_MAX)).calories == (
        models.MEAL_NUMERIC_MAX
    )
    assert GoalsIn(calorie_goal=500).calorie_goal == 500
    assert GoalsIn(calorie_goal=10000).calorie_goal == 10000
    with pytest.raises(ValidationError):
        MealCreate(**sample_meal(calories=value))


def test_quota_bound_matches_the_postgres_integer_column():
    """The int32 cap is not an arbitrary number — it is the column's width."""
    assert models.INT32_MAX == 2**31 - 1
    assert QuotaIn(max_private_recipes=models.INT32_MAX).max_private_recipes == models.INT32_MAX
    assert QuotaIn(max_private_recipes=0).max_private_recipes == 0
    assert QuotaIn(max_private_recipes=None).max_private_recipes is None
    with pytest.raises(ValidationError):
        QuotaIn(max_private_recipes=models.INT32_MAX + 1)
    with pytest.raises(ValidationError):
        QuotaIn(max_private_recipes=-1)


# ---------------------------------------------------------------------------
# Over HTTP: a rejected non-finite value must be a 422 in the standard
# envelope, must be parseable by a strict JSON client, and must never reach
# the database.
# ---------------------------------------------------------------------------

def _raw_meal_body(field: str, literal: str) -> bytes:
    """A meal body with `field` set to a bare non-finite JSON literal.

    Built by string substitution because `json.dumps` — on BOTH sides, the
    httpx `json=` helper included — refuses to emit NaN/Infinity. A test that
    wants to send them has to write the bytes itself.
    """
    payload = {**sample_meal(), field: "@@literal@@"}
    return json.dumps(payload).replace('"@@literal@@"', literal).encode()


@pytest.mark.parametrize("literal", NON_FINITE_LITERALS)
def test_non_finite_floats_are_rejected_and_never_persisted(client, auth, literal):
    r = client.post(
        MEALS,
        content=_raw_meal_body("calories", literal),
        headers={**auth, "Content-Type": "application/json"},
    )
    assert r.status_code == 422, (literal, r.status_code, r.text[:200])
    err = strict_json(r.text)["error"]
    assert err["code"] == "validation_error"
    assert err["message"]
    assert isinstance(err["details"], dict) and err["details"]
    assert err["details"]["errors"][0]["loc"][-1] == "calories"

    # The poison never landed, so every read of the domain still works —
    # before the boundary fix these all answered 500 forever.
    listing = client.get(MEALS, headers=auth)
    assert listing.status_code == 200, listing.text[:200]
    assert strict_json(listing.text) == {
        "total": 0, "items": [],
        "pagination": {"page": 1, "limit": 20, "total": 0, "total_pages": 0,
                       "has_next": False, "has_prev": False},
    }
    assert client.get("/api/v1/meals/summary/2024-01-01", headers=auth).status_code == 200
    assert client.get("/api/v1/meals/summary/weekly?end=2024-01-01",
                      headers=auth).status_code == 200
    assert client.get("/api/v1/me", headers=auth).status_code == 200


@pytest.mark.parametrize("field", ["quantity", "calories", "protein", "carbs", "fat",
                                   "fiber", "sugar"])
def test_non_finite_floats_are_rejected_in_every_numeric_field(client, auth, field):
    r = client.post(
        MEALS,
        content=_raw_meal_body(field, "NaN"),
        headers={**auth, "Content-Type": "application/json"},
    )
    assert r.status_code == 422, (field, r.text[:200])
    assert strict_json(r.text)["error"]["details"]["errors"][0]["loc"][-1] == field
    assert client.get(MEALS, headers=auth).json()["total"] == 0


def test_update_rejects_non_finite_floats_over_http(client, auth):
    created = client.post(MEALS, headers=auth, json=sample_meal()).json()
    r = client.put(
        f"{MEALS}/{created['id']}",
        content=b'{"calories":Infinity}',
        headers={**auth, "Content-Type": "application/json"},
    )
    assert r.status_code == 422, r.text[:200]
    assert strict_json(r.text)["error"]["code"] == "validation_error"
    # The stored row is untouched and still readable.
    after = client.get(f"{MEALS}/{created['id']}", headers=auth)
    assert after.status_code == 200
    assert strict_json(after.text)["calories"] == sample_meal()["calories"]


# ---------------------------------------------------------------------------
# The last-resort handler. An unexpected server-side failure must still answer
# in the one envelope every other failure uses — never as a bare
# `Internal Server Error`, and never with the cause attached.
# ---------------------------------------------------------------------------

LEAKY_MESSAGE = (
    'psycopg.errors.SyntaxError: syntax error at or near "FROM"\n'
    'LINE 1: SELECT * FROM dietapp.meals WHERE user_id = 1'
)


def test_unhandled_exception_still_returns_the_standard_envelope(client, auth, monkeypatch):
    async def boom(*args, **kwargs):
        raise RuntimeError(LEAKY_MESSAGE)

    monkeypatch.setattr(agg, "list_meals", boom)
    # Starlette re-raises after running an installed Exception handler (so the
    # server can log it), so the client must opt out of that re-raise to see
    # the response a real caller gets. No `with`: the `client` fixture already
    # ran the lifespan and owns the pool.
    probe = TestClient(app, raise_server_exceptions=False)
    r = probe.get(MEALS, headers=auth)

    assert r.status_code == 500
    assert strict_json(r.text) == {
        "error": {
            "code": "internal_error",
            "message": "Internal server error",
            "details": {},
        }
    }
    for forbidden in (
        "RuntimeError", "Traceback", "psycopg", "SyntaxError", "SELECT",
        "dietapp", "/srv/", "/home/", "boom",
    ):
        assert forbidden not in r.text, forbidden


def test_the_500_envelope_still_carries_the_security_headers(client, auth, monkeypatch):
    # ServerErrorMiddleware is the OUTERMOST layer, so this response never
    # passes back through SecurityHeadersMiddleware / CacheHeadersMiddleware.
    # main.py sets both explicitly to keep "security headers on every
    # response" (docs/STACK.md §5) true for 500s too.
    async def boom(*args, **kwargs):
        raise RuntimeError("nope")

    monkeypatch.setattr(agg, "list_meals", boom)
    r = TestClient(app, raise_server_exceptions=False).get(MEALS, headers=auth)
    assert r.status_code == 500
    assert r.headers["x-content-type-options"] == "nosniff"
    assert r.headers["x-frame-options"] == "DENY"
    assert r.headers["referrer-policy"] == "no-referrer"
    assert r.headers["cache-control"] == "no-store"


def test_json_safe_normalises_everything_that_is_not_json():
    # The sanitiser behind the 422 handler: only non-finite floats can actually
    # come out of pydantic, but the fallbacks are what keep an unexpected value
    # from turning a correct rejection into a 500.
    from app.main import _json_safe

    assert _json_safe(1.5) == 1.5
    assert _json_safe(float("nan")) == "nan"
    assert _json_safe(float("inf")) == "inf"
    assert _json_safe(float("-inf")) == "-inf"
    assert _json_safe({"a": [1, float("nan"), "x", None, True]}) == {
        "a": [1, "nan", "x", None, True],
    }
    # bool must survive as a bool, not be coerced through the int branch.
    assert _json_safe(True) is True
    # Anything exotic degrades to a repr instead of escaping.
    assert _json_safe(ValueError("x")) == "ValueError('x')"
    strict_json(json.dumps(_json_safe({"v": float("nan")})))


def test_text_and_numeric_guards_raise_directly():
    """The shared helpers are also part of the module's contract for direct
    callers; exercise the raise arms that pydantic normally short-circuits."""
    with pytest.raises(ValueError):
        models._check_no_nul("a\x00b")
    with pytest.raises(ValueError):
        models._check_finite(float("nan"))
    with pytest.raises(ValueError):
        models._check_non_negative(-1)


def test_cache_control_covers_every_response_class():
    from app.main import _cache_control

    assert _cache_control("/api/v1/meals") == "no-store"
    assert _cache_control("/healthz") == "no-store"
    assert _cache_control("/") == "no-store"
    assert _cache_control("/index.html") == "no-store"
    assert _cache_control("/main.dart.js") == "no-cache, must-revalidate"
    assert _cache_control("/assets/foo.png") == "public, max-age=3600"
    assert _cache_control("/canvaskit/canvaskit.wasm") == "public, max-age=3600"
    assert _cache_control("/favicon.ico") is None
