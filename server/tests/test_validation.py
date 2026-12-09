import pytest
from conftest import sample_meal
from pydantic import ValidationError

from app.models import ErrorDetail, LoginIn, MealCreate, MealUpdate, TokenOut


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


@pytest.mark.parametrize("field", ["meal_name", "unit"])
def test_blank_strings_are_rejected(field):
    for blank in ("", "   ", "\t\n"):
        with pytest.raises(ValidationError):
            MealCreate(**sample_meal(**{field: blank}))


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
        MealUpdate(quantity=0)
    with pytest.raises(ValidationError):
        MealUpdate(time="99:99")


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
