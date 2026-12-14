"""Pure plan calculation (app/plan.py) — docs/ONBOARDING.md §5 / §11.

No database, no HTTP: every case pins the formula, the caps and the rounding
with an injected ``today`` so the suite never depends on the wall clock.
"""

from datetime import date

import pytest

from app import plan, user_settings

TODAY = date(2026, 12, 14)


def _calc(**overrides):
    base = {
        "sex": "female",
        "birth_year": 1994,  # age 32 on TODAY
        "height_cm": 168.0,
        "weight_kg": 72.0,
        "activity_level": "light",
        "goal_type": "maintain",
        "goal_weight_kg": None,
        "goal_rate_kg_per_week": None,
        "diet_style": "balanced",
        "safety_flags": [],
        "today": TODAY,
    }
    base.update(overrides)
    return plan.calculate(**base)


def test_worked_example_is_the_pinned_plan():
    result = _calc(
        goal_type="lose",
        goal_weight_kg=65.0,
        goal_rate_kg_per_week=0.25,
    )
    assert result["bmr"] == 1449
    assert result["tdee"] == 1992
    assert result["plan_mode"] == "lose"
    assert result["effective_rate_kg_per_week"] == 0.25
    # 7 kg / 0.25 kg/wk = 28 weeks = 196 days after TODAY.
    assert result["projected_date"] == "2027-06-28"
    assert result["goals"] == {
        "calorie_goal": 1720,
        "protein_goal": 129,
        "carbs_goal": 170,
        "fat_goal": 58,
        "fiber_goal": 24,
        "sugar_goal": 43,
    }


def test_male_constants_differ_by_166_kcal():
    female = _calc(today=TODAY)
    male = _calc(sex="male", today=TODAY)
    assert male["bmr"] - female["bmr"] == 166
    # Same body, same activity: the male TDEE is exactly 166 * factor higher.
    assert male["tdee"] == round((female["bmr"] + 166) * plan.ACTIVITY_FACTORS["light"])
    assert female["plan_mode"] == male["plan_mode"] == "maintain"


def test_maintain_is_tdee_with_no_rate_or_date():
    result = _calc(goal_type="maintain")
    assert result["plan_mode"] == "maintain"
    assert result["goals"]["calorie_goal"] == round(result["tdee"], -1)
    assert result["effective_rate_kg_per_week"] is None
    assert result["projected_date"] is None


def test_gain_applies_a_capped_surplus_and_project_date():
    result = _calc(
        weight_kg=60.0,
        height_cm=165.0,
        goal_type="gain",
        goal_weight_kg=65.0,
        goal_rate_kg_per_week=0.5,
    )
    assert result["plan_mode"] == "gain"
    # 0.5 kg/wk requested = 550 kcal, capped at 500.
    assert result["effective_rate_kg_per_week"] == 0.45
    assert result["goals"]["calorie_goal"] == round(
        (plan.bmr(
            sex="female", weight_kg=60.0, height_cm=165.0,
            birth_year=1994, today=TODAY,
        ) * plan.ACTIVITY_FACTORS["light"]) + 500,
        -1,
    )
    assert result["projected_date"] is not None


def test_gain_at_quarter_rate_uses_275_kcal():
    result = _calc(
        goal_type="gain",
        goal_weight_kg=75.0,
        goal_rate_kg_per_week=0.25,
    )
    # 0.25 kg/wk = 275 kcal, not 250; the pinned kcal makes that regression loud.
    assert result["effective_rate_kg_per_week"] == 0.25
    assert result["goals"]["calorie_goal"] == 2270


def test_deficit_is_capped_at_25_percent_of_tdee():
    # High TDEE, high rate: 25% of TDEE is the binding cap (below 750 and
    # below the 1%-bodyweight/week cap).
    result = _calc(
        weight_kg=80.0,
        height_cm=180.0,
        activity_level="active",
        goal_type="lose",
        goal_weight_kg=70.0,
        goal_rate_kg_per_week=0.75,
    )
    tdee = plan.tdee(
        sex="female", weight_kg=80.0, height_cm=180.0,
        birth_year=1994, activity_level="active", today=TODAY,
    )
    capped = 0.25 * tdee
    assert result["effective_rate_kg_per_week"] == round(
        capped * 7 / 7700, 2
    )


def test_deficit_is_capped_at_750_kcal():
    result = _calc(
        weight_kg=100.0,
        height_cm=180.0,
        activity_level="very_active",
        goal_type="lose",
        goal_weight_kg=90.0,
        goal_rate_kg_per_week=0.75,
    )
    tdee = plan.tdee(
        sex="female", weight_kg=100.0, height_cm=180.0,
        birth_year=1994, activity_level="very_active", today=TODAY,
    )
    assert result["goals"]["calorie_goal"] == round(tdee - 750, -1)
    assert result["effective_rate_kg_per_week"] == round(750 * 7 / 7700, 2)


def test_deficit_is_capped_at_one_percent_bodyweight_per_week():
    result = _calc(
        sex="male",
        weight_kg=50.0,
        height_cm=200.0,
        goal_type="lose",
        goal_weight_kg=48.0,
        goal_rate_kg_per_week=0.75,
    )
    tdee = plan.tdee(
        sex="male", weight_kg=50.0, height_cm=200.0,
        birth_year=1994, activity_level="light", today=TODAY,
    )
    capped = 0.01 * 50.0 * 7700 / 7  # 550 kcal
    assert result["goals"]["calorie_goal"] == round(tdee - capped, -1)
    assert result["effective_rate_kg_per_week"] == 0.5


def test_calorie_floor_clamps_a_low_tdee_and_reports_the_slower_rate():
    result = _calc(
        weight_kg=45.0,
        height_cm=150.0,
        activity_level="sedentary",
        goal_type="lose",
        goal_weight_kg=43.0,
        goal_rate_kg_per_week=0.75,
    )
    tdee = plan.tdee(
        sex="female", weight_kg=45.0, height_cm=150.0,
        birth_year=1994, activity_level="sedentary", today=TODAY,
    )
    assert result["goals"]["calorie_goal"] == 1200
    assert result["effective_rate_kg_per_week"] == round(
        (tdee - 1200) * 7 / 7700, 2
    )
    # The requested 0.75 kg/wk was clamped to a much slower effective rate.
    assert result["effective_rate_kg_per_week"] < 0.75


@pytest.mark.parametrize(("sex", "floor"), [("female", 1200), ("male", 1500)])
def test_floor_above_tdee_clamps_lose_rate_to_zero(sex, floor):
    """A floor that consumes the whole deficit reports 0, never a negative rate.

    Female 70y / 150 cm / 45 kg sedentary has TDEE ~1052 (<1200); the male
    equivalent has TDEE ~1251 (<1500). Both are valid inputs.
    """
    result = _calc(
        sex=sex,
        birth_year=1956,  # age 70
        height_cm=150.0,
        weight_kg=45.0,
        activity_level="sedentary",
        goal_type="lose",
        goal_weight_kg=44.0,
        goal_rate_kg_per_week=0.25,
    )
    assert result["tdee"] < floor
    assert result["plan_mode"] == "lose"
    assert result["goals"]["calorie_goal"] == floor
    assert result["effective_rate_kg_per_week"] == 0.0
    assert result["projected_date"] is None


def test_gain_floor_recomputes_from_the_actual_surplus():
    """The gain floor can exceed TDEE + requested surplus; rate follows reality."""
    result = _calc(
        sex="female",
        birth_year=1926,  # age 100; TDEE below 1200
        height_cm=150.0,
        weight_kg=45.0,
        activity_level="sedentary",
        goal_type="gain",
        goal_weight_kg=46.0,
        goal_rate_kg_per_week=0.25,
    )
    raw_tdee = plan.tdee(
        sex="female", weight_kg=45.0, height_cm=150.0,
        birth_year=1926, activity_level="sedentary", today=TODAY,
    )
    assert raw_tdee < 1200
    assert result["goals"]["calorie_goal"] == 1200
    assert result["effective_rate_kg_per_week"] == round(
        max(0.0, (1200 - raw_tdee) * 7 / 7700), 2
    )
    assert result["effective_rate_kg_per_week"] > 0
    assert result["projected_date"] is not None


def test_goal_field_vocabulary_matches_user_settings():
    assert plan.GOAL_FIELDS == user_settings.GOAL_FIELDS


def test_high_bmi_protein_uses_the_goal_reference_weight():
    profile = {
        "weight_kg": 100.0,
        "height_cm": 165.0,
        "plan_mode": "lose",
        "goal_weight_kg": 80.0,
    }
    assert plan.reference_weight(**profile) == 80.0
    # A high-BMI maintainer uses the weight at BMI 30, not the raw weight.
    assert plan.reference_weight(
        weight_kg=100.0, height_cm=165.0, plan_mode="maintain", goal_weight_kg=None
    ) == pytest.approx(30.0 * 1.65 * 1.65)
    result = _calc(
        weight_kg=100.0,
        height_cm=165.0,
        goal_type="lose",
        goal_weight_kg=80.0,
        goal_rate_kg_per_week=0.5,
    )
    # Protein is clamped to >= 1.6 g/kg of the REFERENCE (80 kg), so it must be
    # far below 1.6 g/kg of the raw 100 kg.
    assert result["goals"]["protein_goal"] < 1.6 * 100


@pytest.mark.parametrize("flags", [
    ["eating_disorder_history"],
    ["pregnancy_breastfeeding"],
])
def test_safety_flag_forces_maintenance(flags):
    result = _calc(
        goal_type="lose",
        goal_weight_kg=65.0,
        goal_rate_kg_per_week=0.5,
        safety_flags=flags,
    )
    assert result["plan_mode"] == "maintain"
    assert result["effective_rate_kg_per_week"] is None
    assert result["projected_date"] is None
    assert result["goals"]["calorie_goal"] == round(result["tdee"], -1)


def test_minor_is_forced_to_maintenance():
    result = _calc(
        birth_year=2009,  # age 17
        goal_type="gain",
        goal_weight_kg=80.0,
        goal_rate_kg_per_week=0.25,
    )
    assert result["plan_mode"] == "maintain"
    assert result["effective_rate_kg_per_week"] is None
    assert result["projected_date"] is None


def test_projected_date_uses_the_injected_today():
    a = _calc(
        goal_type="lose", goal_weight_kg=65.0,
        goal_rate_kg_per_week=0.25, today=date(2026, 1, 1),
    )
    b = _calc(
        goal_type="lose", goal_weight_kg=65.0,
        goal_rate_kg_per_week=0.25, today=date(2027, 1, 1),
    )
    assert a["projected_date"] == "2026-07-16"
    assert b["projected_date"] == "2027-07-16"


def test_output_has_the_documented_shape():
    result = _calc()
    assert set(result) == {
        "goals", "plan_mode", "effective_rate_kg_per_week",
        "projected_date", "bmr", "tdee",
    }
    assert set(result["goals"]) == set(plan.GOAL_FIELDS)
    assert isinstance(result["bmr"], int)
    assert isinstance(result["tdee"], int)
    for field in plan.GOAL_FIELDS:
        assert isinstance(result["goals"][field], int)
