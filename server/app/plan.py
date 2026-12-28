"""Pure calorie / macro plan calculation (docs/ONBOARDING.md §5).

No database, no FastAPI: every function takes plain numbers and returns plain
values, so the formula is deterministic and trivially testable. ``today`` is
injectable everywhere a date is derived. The server is authoritative at commit;
the Flutter client may preview with the same formula but never stores it.

Constants are deliberately module-level so the tests and the client contract
can pin them.
"""

from datetime import date, datetime, timedelta

# Bumped whenever the formula changes in a way that should trigger a
# recalculation prompt. Stored on the profile row with the computed targets.
PLAN_FORMULA_VERSION = 1

ACTIVITY_FACTORS = {
    "sedentary": 1.2,
    "light": 1.375,
    "moderate": 1.55,
    "active": 1.725,
    "very_active": 1.9,
}

# Goal -> permitted pace presets (kg/week). Recomp is reserved for v2 and is
# deliberately absent from the v1 API.
GOAL_RATES = {
    "lose": (0.25, 0.5, 0.75),
    "gain": (0.25, 0.5),
}

# "not_disclosed" = the question was skipped; like every flag it forces the
# maintenance plan, because a deficit cannot be assumed to be safe.
SAFETY_FLAGS = ("pregnancy_breastfeeding", "eating_disorder_history", "not_disclosed")

# Diet-style macro shares (protein, carbs, fat) of target calories. Vegetarian
# and vegan use the balanced split in v1 (only a protein-floor warning differs
# in the UI).
DIET_SHARES = {
    "balanced": (0.30, 0.40, 0.30),
    "high_protein": (0.35, 0.35, 0.30),
    "lower_carb": (0.30, 0.25, 0.45),
    "vegetarian": (0.30, 0.40, 0.30),
    "vegan": (0.30, 0.40, 0.30),
}

CALORIE_FLOOR = {"female": 1200, "male": 1500}

# kcal in one kilogram of body mass, and days in a week: used for the
# requested deficit/surplus and the effective-rate recomputation.
KCAL_PER_KG = 7700.0
DAYS_PER_WEEK = 7.0

GOAL_FIELDS = (
    "calorie_goal",
    "protein_goal",
    "carbs_goal",
    "fat_goal",
    "fiber_goal",
    "sugar_goal",
)


def _as_date(value: date | datetime | None) -> date:
    if value is None:
        return date.today()
    if isinstance(value, datetime):
        return value.date()
    return value


def age_from_birth_year(birth_year: int, today: date | datetime | None = None) -> int:
    return _as_date(today).year - int(birth_year)


def bmr(*, sex: str, weight_kg: float, height_cm: float, birth_year: int,
        today: date | datetime | None = None) -> float:
    """Mifflin-St Jeor basal metabolic rate (kcal/day), unrounded."""
    age = age_from_birth_year(birth_year, today)
    base = 10.0 * weight_kg + 6.25 * height_cm - 5.0 * age
    return base - 161.0 if sex == "female" else base + 5.0


def tdee(*, sex: str, weight_kg: float, height_cm: float, birth_year: int,
         activity_level: str, today: date | datetime | None = None) -> float:
    return bmr(
        sex=sex,
        weight_kg=weight_kg,
        height_cm=height_cm,
        birth_year=birth_year,
        today=today,
    ) * ACTIVITY_FACTORS[activity_level]


def _bmi(weight_kg: float, height_cm: float) -> float:
    height_m = height_cm / 100.0
    return weight_kg / (height_m * height_m)


def reference_weight(*, weight_kg: float, height_cm: float, plan_mode: str,
                     goal_weight_kg: float | None) -> float:
    """Macro reference weight (docs/ONBOARDING.md §5.5).

    Current weight normally. At BMI >= 30 the scale is driven by the
    goal/reference rather than the raw current mass: the goal weight for a
    loss plan, otherwise the weight at BMI 30.
    """
    bmi = _bmi(weight_kg, height_cm)
    height_m = height_cm / 100.0
    if bmi >= 30.0:
        if plan_mode == "lose" and goal_weight_kg is not None:
            return float(goal_weight_kg)
        return 30.0 * height_m * height_m
    return float(weight_kg)


def _clamp(value: float, low: float, high: float) -> float:
    return max(low, min(high, value))


def _round_to_10(value: float) -> int:
    return int(round(value / 10.0)) * 10


def _round_grams(value: float) -> int:
    return int(round(value))


def calculate(
    *,
    sex: str,
    birth_year: int,
    height_cm: float,
    weight_kg: float,
    activity_level: str,
    goal_type: str,
    goal_weight_kg: float | None = None,
    goal_rate_kg_per_week: float | None = None,
    diet_style: str = "balanced",
    safety_flags: list[str] | tuple[str, ...] = (),
    today: date | datetime | None = None,
) -> dict:
    """Compute the daily plan for a profile.

    Any safety flag, or an age below 18, forces the *effective* plan mode to
    maintenance: no deficit, no surplus, no projected date. The caller still
    stores the user's intended ``goal_type`` separately.

    Returns ``{goals, plan_mode, effective_rate_kg_per_week, projected_date,
    bmr, tdee}``. ``goals`` is the six ``user_settings`` fields, already
    rounded for the wire (kcal to the nearest 10, grams to the nearest whole
    gram).
    """
    today = _as_date(today)
    age = age_from_birth_year(birth_year, today)
    override = bool(safety_flags) or age < 18
    plan_mode = "maintain" if override else goal_type

    bmr_value = bmr(
        sex=sex, weight_kg=weight_kg, height_cm=height_cm,
        birth_year=birth_year, today=today,
    )
    tdee_value = bmr_value * ACTIVITY_FACTORS[activity_level]

    effective_rate: float | None = None
    if plan_mode == "lose":
        if goal_rate_kg_per_week is None:
            # The API rejects this before it reaches here; keep the pure
            # function total rather than raising a bare KeyError/TypeError.
            raise ValueError("a lose plan needs goal_rate_kg_per_week")
        requested_deficit = goal_rate_kg_per_week * KCAL_PER_KG / DAYS_PER_WEEK
        max_deficit = min(
            0.25 * tdee_value,
            750.0,
            0.01 * weight_kg * KCAL_PER_KG / DAYS_PER_WEEK,
        )
        target = tdee_value - min(requested_deficit, max_deficit)
        target = max(target, float(CALORIE_FLOOR[sex]))
        # A floor that consumes the whole deficit must report rate 0, never a
        # negative rate (the plan still keeps the user's "lose" intent; the
        # client renders "no deficit available at the minimum calorie floor").
        effective_rate = max(
            0.0,
            (tdee_value - target) * DAYS_PER_WEEK / KCAL_PER_KG,
        )
    elif plan_mode == "gain":
        if goal_rate_kg_per_week is None:
            raise ValueError("a gain plan needs goal_rate_kg_per_week")
        surplus = min(
            goal_rate_kg_per_week * KCAL_PER_KG / DAYS_PER_WEEK,
            500.0,
        )
        target = tdee_value + surplus
        # Same floor as loss: if it raises the target above the requested
        # surplus, recompute the effective rate from the ACTUAL surplus (never
        # negative).
        target = max(target, float(CALORIE_FLOOR[sex]))
        effective_rate = max(
            0.0,
            (target - tdee_value) * DAYS_PER_WEEK / KCAL_PER_KG,
        )
    else:
        # maintain (and the reserved recomp vocabulary, which the v1 API
        # rejects): eat at maintenance.
        target = tdee_value

    projected = None
    if (
        plan_mode in ("lose", "gain")
        and goal_weight_kg is not None
        and effective_rate is not None
        and effective_rate > 0
    ):
        days = round(abs(weight_kg - goal_weight_kg) / effective_rate * DAYS_PER_WEEK)
        projected = (today + timedelta(days=days)).isoformat()

    protein_share, carbs_share, fat_share = DIET_SHARES.get(
        diet_style, DIET_SHARES["balanced"]
    )
    ref = reference_weight(
        weight_kg=weight_kg,
        height_cm=height_cm,
        plan_mode=plan_mode,
        goal_weight_kg=goal_weight_kg,
    )
    protein = _clamp(
        protein_share * target / 4.0,
        1.6 * ref,
        2.2 * ref,
    )
    # Fat uses the SAME reference weight as protein: current weight, the goal
    # weight only for a loss plan at BMI >= 30, otherwise the weight at BMI 30.
    fat = max(
        fat_share * target / 9.0,
        0.8 * ref,
        0.20 * target / 9.0,
    )
    # Keep the macro grams internally consistent with the rounded labels: the
    # pinned worked example (72 kg -> 129 P / 58 F) derives carbs from those
    # rounded values and the unrounded target, not from the pre-rounding
    # fractions (which would overstate the remainder by ~0.8 g).
    protein_goal = _round_grams(protein)
    fat_goal = _round_grams(fat)
    carbs = max((target - protein_goal * 4.0 - fat_goal * 9.0) / 4.0, 0.0)
    fiber = 14.0 * target / 1000.0
    sugar = 0.10 * target / 4.0

    return {
        "goals": {
            "calorie_goal": _round_to_10(target),
            "protein_goal": protein_goal,
            "carbs_goal": _round_grams(carbs),
            "fat_goal": fat_goal,
            "fiber_goal": _round_grams(fiber),
            "sugar_goal": _round_grams(sugar),
        },
        "plan_mode": plan_mode,
        "effective_rate_kg_per_week": (
            None if effective_rate is None else round(effective_rate, 2)
        ),
        "projected_date": projected,
        "bmr": int(round(bmr_value)),
        "tdee": int(round(tdee_value)),
    }
