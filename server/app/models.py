import math
import re
from datetime import datetime
from typing import Annotated, Literal, Optional

from pydantic import (
    AfterValidator,
    AliasChoices,
    BaseModel,
    BeforeValidator,
    ConfigDict,
    Field,
    field_validator,
    model_validator,
)

DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
TIME_RE = re.compile(r"^([01]?\d|2[0-3]):[0-5]\d$")
# 3-32 chars, starting alphanumeric; dots/underscores/hyphens allowed inside.
USERNAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]{2,31}$")
# Deliberately permissive: uniqueness and deliverability matter more than
# shape, and a strict RFC regex rejects real addresses.
EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")

# Columns that are genuinely nullable, so an explicit null on update is legal.
NULLABLE_FIELDS = {"protein", "carbs", "fat", "fiber", "sugar", "notes"}

# `meal_name` is canonical; `mealName` is accepted as an alias because the
# pre-migration Express API used camelCase and existing clients still send it.
# New clients must send `meal_name`.
NAME_ALIAS = AliasChoices("meal_name", "mealName")

# --- Numeric wire types ------------------------------------------------------
#
# Every number this API accepts has to survive two more serialisations after it
# is validated: the JSON body that echoes it back, and the Postgres column it
# is stored in. Bound BOTH at this boundary — nothing downstream can recover.
#
# Floats. Python's json parser happily produces float('nan') / float('inf')
# for the `NaN`, `Infinity` and `1e400` literals, and NaN defeats every
# comparison (`nan < 0` is False), so an unvalidated non-finite float sails
# through the domain validators below, is committed by Postgres, and then
# makes json.dumps(allow_nan=False) fail on EVERY later read of that row — one
# request permanently bricks the whole domain for its owner. `allow_inf_nan=
# False` rejects them here; `_check_finite` is the second gate, so a field that
# forgets the annotation still cannot store a NaN.
#
# Integers. Postgres `integer` is 32-bit: an unbounded Python int that
# overflows it is a NumericValueOutOfRange 500, not a validation error. Bound
# every integer to the width of the column it lands in.
FiniteFloat = Annotated[float, Field(allow_inf_nan=False)]

# Finite is not enough for a meal field: two finite-but-huge rows (e.g.
# `calories = 1e308`) overflow Postgres `sum(double precision)` and would brick
# every later daily/weekly summary for their owner with a 500. Bound each value
# to a magnitude no legitimate single meal can reach, well below where a sum
# over a realistic number of rows could overflow. 1e6 is ~500x a large 2000 kcal
# meal and orders of magnitude above any macro/quantity a person logs, so it is
# a storage-sanity ceiling, not diet advice.
MEAL_NUMERIC_MAX = 1_000_000.0
# ge=0 as well as the ceiling: a negative meal macro/quantity is never
# legitimate input. The aggregate SQL keeps its own negative clamp as
# defence-in-depth for pre-existing rows, but new data is rejected here.
MealNumeric = Annotated[float, Field(allow_inf_nan=False, ge=0, le=MEAL_NUMERIC_MAX)]

INT32_MAX = 2**31 - 1
NonNegativeInt32 = Annotated[int, Field(ge=0, le=INT32_MAX)]


def _check_date(value: str) -> str:
    if not DATE_RE.match(value):
        raise ValueError("date must be in YYYY-MM-DD format")
    try:
        datetime.strptime(value, "%Y-%m-%d")
    except ValueError:
        raise ValueError(f"date is not a real calendar date: {value}")
    return value


def _check_time(value: str) -> str:
    if not TIME_RE.match(value):
        raise ValueError("time must be in HH:MM 24-hour format")
    return value


def _check_no_nul(value: str) -> str:
    """Reject NUL bytes in text.

    Postgres ``text`` cannot store ``\\x00``, so a NUL that reaches the driver
    would fail at flush time as a generic 500 instead of a clean 422. Reject it
    at the request boundary, before any query runs.
    """
    if "\x00" in value:
        raise ValueError("must not contain NUL characters")
    return value


# Free-text query-string value. A NUL byte cannot be stored in Postgres `text`
# and, bound straight into a query (e.g. the `fold(%s)` lookup behind food /
# recipe search), raises a driver DataError that surfaces as a 500. Annotating
# the query parameter with this type rejects it at the request boundary, so the
# standard 422 envelope answers instead. Every free-text search parameter uses
# this one guard.
NulFreeText = Annotated[str, AfterValidator(_check_no_nul)]

# --- optional numeric query filters (close-out E) ----------------------------
# An UNTOUCHED filter arrives as an EMPTY query-string value ('minCalories=&')
# from plain HTML forms and hand-rolled clients; that must read as ABSENT,
# not 422. Empty-after-whitespace only — real garbage ('abc') keeps the
# standard 422 envelope, and the None default stays for fully-absent params.
def _check_empty_to_none(value):
    if isinstance(value, str) and not value.strip():
        return None
    return value


# FastAPI quirk (pinned by tests/test_off_search): validators only apply to
# a query param when they are INSIDE the Annotated type used with
# `Annotated[..., Query(alias=...)]` — a Query(allow_inf_nan=False) kwarg
# builds its own parser that silently runs BEFORE outer Annotated validators
# and rejects '' before any coercion. The finite check mirrors
# FiniteFloat's guarantee for body fields (NaN defeats every ordering
# comparison in the calorie predicate; see the class comment above).
def _check_finite_number(value):
    if value is not None and not math.isfinite(value):
        raise ValueError("must be a finite number")
    return value


OptionalQueryFloat = Annotated[
    float | None, BeforeValidator(_check_empty_to_none),
    AfterValidator(_check_finite_number),
]


def _check_non_blank(value: str) -> str:
    _check_no_nul(value)
    if not value.strip():
        raise ValueError("must be a non-empty string")
    return value


def _check_finite(value: float) -> float:
    """Reject NaN/Infinity before any comparison is attempted.

    Must run FIRST: NaN makes every ordering comparison False, so a `<= 0` or
    `< 0` guard on its own silently passes it through.
    """
    if not math.isfinite(value):
        raise ValueError("must be a finite number")
    return value


def _check_positive(value: float) -> float:
    _check_finite(value)
    if value <= 0:
        raise ValueError("quantity must be greater than 0")
    return value


def _check_non_negative(value: Optional[float]) -> Optional[float]:
    if value is not None:
        _check_finite(value)
        if value < 0:
            raise ValueError("must be greater than or equal to 0")
    return value


class LoginIn(BaseModel):
    username: str
    password: str


class PasswordChangeIn(BaseModel):
    """POST /api/v1/me/password. Length of `new_password` is enforced by the
    users domain (MIN_PASSWORD_LENGTH), not here, so every entry point — API,
    admin reset, CLI — shares one rule."""

    current_password: str
    new_password: str


# --- Personal Access Tokens (B8a) -------------------------------------------
#
# A PAT is minted on the user's own /me surface and shown exactly once. `name`
# is a human label; `current_password` is a re-auth proof. The full token only
# ever appears in PatCreatedOut.token.
PAT_NAME_MAX = 100


class PatCreateIn(BaseModel):
    """POST /api/v1/me/tokens body."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=PAT_NAME_MAX)
    current_password: str = Field(min_length=1)

    @field_validator("name")
    @classmethod
    def _validate_name(cls, v):
        return _check_non_blank(v)


class PatOut(BaseModel):
    """A token as listed. Never contains `token_hash` or the plaintext token.

    `scopes` is stored as JSON text and exposed as an array; v1 always shows
    `["*"]`. `active` is derived from `revoked_at IS NULL AND (expires_at IS
    NULL OR expires_at > now())` — v1 never sets `expires_at`, but the expiry
    clause keeps an expired row from ever being labelled active.
    """

    id: int
    name: str
    token_prefix: str
    scopes: list[str]
    created_at: str
    last_used_at: Optional[str]
    expires_at: Optional[str]
    revoked_at: Optional[str]
    active: bool


class PatCreatedOut(PatOut):
    """The create response: the newly created token PLUS the one-time plaintext
    `token`. This is the only response in the whole API that ever carries it."""

    token: str


class PatListOut(BaseModel):
    """`GET /api/v1/me/tokens` — a page of the caller's tokens.

    Revoked rows are retained for history, so the per-user *active* cap cannot
    bound this list. It is paginated like every other collection: ``total``
    counts every row the caller owns (revoked included) and ``pagination`` is
    the standard offset block (default 50, max 100).
    """

    total: int
    items: list[PatOut]
    pagination: dict


class RegisterIn(BaseModel):
    """POST /api/v1/register — only served while self-registration is enabled
    (docs/REGISTRATION.md; the env default is a seed, an admin toggle wins).
    `captcha_token` is the client half of the captcha EXTENSION POINT;
    users.verify_captcha currently accepts everything."""

    username: str = Field(pattern=USERNAME_RE.pattern)
    password: str = Field(min_length=1)
    email: Optional[str] = Field(default=None, max_length=254, pattern=EMAIL_RE.pattern)
    captcha_token: Optional[str] = None


class RegistrationStatusOut(BaseModel):
    """`GET /api/v1/registration/status` — and the admin GET/POST response.

    Deliberately ONE boolean. The status route is public, so it answers "is
    self-registration available?" and nothing else: no actor, no timestamp, no
    reason for the change. It is always served, whether the switch is on or off.
    """

    enabled: bool


class RegistrationToggleIn(BaseModel):
    """POST /api/v1/admin/registration — the admin's desired state.

    Omitted/typed-wrong `enabled` is a 422; the router then persists the value
    and audits the change.
    """

    enabled: bool


class AdminUserCreateIn(BaseModel):
    username: str = Field(pattern=USERNAME_RE.pattern)
    password: str = Field(min_length=1)
    email: Optional[str] = Field(default=None, max_length=254, pattern=EMAIL_RE.pattern)
    role: Literal["user", "admin"] = "user"


class SuspendIn(BaseModel):
    # The reason is mandatory: it lands in the audit log, and "admin hold"
    # with no explanation is not accountable power.
    reason: str = Field(min_length=1, max_length=500)


class RoleIn(BaseModel):
    role: Literal["user", "admin"]


class QuotaIn(BaseModel):
    """`max_private_recipes` override for the B4 recipe quota. The field is
    REQUIRED and may be explicitly null — null resets to the instance
    default, so "omitted" and "clear the override" cannot be confused.

    Bounded to the width of the `users.max_private_recipes` column (Postgres
    `integer`): an unbounded value that overflows it is a NumericValueOutOfRange
    500 rather than a clean 422.
    """

    max_private_recipes: Optional[NonNegativeInt32]


class AdminPasswordResetIn(BaseModel):
    password: str = Field(min_length=1)


def _reject_set_nulls(model: BaseModel) -> None:
    """Shared "omitted, never null" rule for the settings patch models.

    On a merge-patch surface, "leave unchanged" MUST be expressed by omitting
    the key: an explicit null would be indistinguishable from "unset the
    value" and silently reset stored data.
    """
    for name in model.model_fields_set:
        if getattr(model, name) is None:
            raise ValueError(f"{name} may be omitted but must not be null")


class GoalsIn(BaseModel):
    """Goals patch for PUT /api/v1/me/settings.

    Every field is optional; omitted goals stay unchanged (field-level merge,
    see routers/settings.py). Bounds are storage sanity, not diet advice —
    they exist so nonsense (negatives, 1e9) can never be stored, while every
    legitimate human target passes:

    * calories 500–10 000 kcal/day: below ~500 is starvation-level intake no
      app should accept as a goal; 10 000 exceeds even elite strongman intake.
    * protein/carbs/fat 0–1 000 g: 1 000 g of protein is ~4 000 kcal — an
      intentional extreme, not a typo; the cap only stops absurd magnitudes.
    * fiber 0–200 g and sugar 0–500 g: targets beyond these have no
      physiological meaning (the FDA daily values are 28 g / 50 g).
    """

    model_config = ConfigDict(extra="forbid")

    calorie_goal: Optional[FiniteFloat] = Field(default=None, ge=500, le=10000)
    protein_goal: Optional[FiniteFloat] = Field(default=None, ge=0, le=1000)
    carbs_goal: Optional[FiniteFloat] = Field(default=None, ge=0, le=1000)
    fat_goal: Optional[FiniteFloat] = Field(default=None, ge=0, le=1000)
    fiber_goal: Optional[FiniteFloat] = Field(default=None, ge=0, le=200)
    sugar_goal: Optional[FiniteFloat] = Field(default=None, ge=0, le=500)

    @model_validator(mode="after")
    def _reject_explicit_nulls(self):
        _reject_set_nulls(self)
        return self


class PreferencesIn(BaseModel):
    """Preferences patch for PUT /api/v1/me/settings.

    Shallow-merged into the stored JSONB (Postgres ``||``): sent keys replace,
    unsent keys survive. The key allowlist (``extra="forbid"``) plus the value
    enumerations make the JSONB column unreachable for arbitrary client data.
    The vocabulary mirrors user_settings.PREFERENCE_ENUMS /
    PREFERENCE_INT_RANGES and a test pins the two together; adding a
    preference is a one-commit code change in both files, never a migration.
    """

    model_config = ConfigDict(extra="forbid")

    language: Optional[Literal["en", "pl"]] = None
    theme_mode: Optional[Literal["light", "dark", "system"]] = None
    units: Optional[Literal["metric", "imperial"]] = None
    # ISO-8601 weekday: 1 = Monday … 7 = Sunday (Python isoweekday() and
    # Dart's DateTime.weekday agree).
    week_start_day: Optional[int] = Field(default=None, ge=1, le=7)

    @model_validator(mode="after")
    def _reject_explicit_nulls(self):
        _reject_set_nulls(self)
        return self


# --- Foods, OFF-aware (P2) ----------------------------------------------------


class ScanMissIn(BaseModel):
    """POST /api/v1/foods/scan-miss body (N2).

    DELIBERATELY shape-only here: the digit/width/junk rules are the shared
    ``app.off_rules.normalize_barcode`` (one rule with the P1 loader), applied
    by the router — models.py must not import business modules
    (docs/STACK.md §2). The generous max length just bounds the request; a
    100-digit "barcode" is rejected by the domain validator as
    validation_error, never stored."""

    model_config = ConfigDict(extra="forbid")

    code: str = Field(min_length=1, max_length=64)

    @field_validator("code")
    @classmethod
    def _validate_code(cls, v):
        return _check_no_nul(v)


class SettingsUpdateIn(BaseModel):
    """PUT /api/v1/me/settings body.

    Both sections are optional and an omitted section is untouched — sending
    only goals never wipes preferences, and vice versa. Unknown top-level
    keys are rejected (422) rather than ignored.

    "Leave unchanged" is OMISSION at this level too (docs/STACK.md §4): an
    explicit top-level null is a 422, exactly as it already is for the fields
    inside GoalsIn and PreferencesIn. Without this validator the three settings
    models would disagree about the same contract.
    """

    model_config = ConfigDict(extra="forbid")

    goals: Optional[GoalsIn] = None
    preferences: Optional[PreferencesIn] = None

    @model_validator(mode="after")
    def _reject_explicit_nulls(self):
        _reject_set_nulls(self)
        return self


# --- Onboarding (B9) --------------------------------------------------------
#
# The request body for POST /me/onboarding, PUT /me/profile and the read-only
# POST /me/onboarding/preview. Static shape/range/enum validation lives here;
# the cross-field rules (goal direction, pace presets, BMI floors, safety
# override, custom-target conflict) live in the profile domain so completion
# and preview share exactly one implementation.
ONBOARDING_ACTIVITIES = ("sedentary", "light", "moderate", "active", "very_active")
ONBOARDING_DIET_STYLES = (
    "balanced", "high_protein", "lower_carb", "vegetarian", "vegan",
)
ONBOARDING_SAFETY_FLAGS = ("pregnancy_breastfeeding", "eating_disorder_history")


class OnboardingIn(BaseModel):
    """Profile + goal input for onboarding completion, update and preview.

    ``age`` is the wizard's input; the server stores ``birth_year`` so the
    estimate does not go stale as years pass. ``recomp`` is deliberately not a
    permitted ``goal_type`` in v1 even though the DB constraint reserves it.
    """

    model_config = ConfigDict(extra="forbid")

    sex: Literal["female", "male"]
    age: int = Field(ge=13, le=100)
    height_cm: FiniteFloat = Field(ge=120, le=230)
    weight_kg: FiniteFloat = Field(ge=30, le=300)
    activity_level: Literal[
        "sedentary", "light", "moderate", "active", "very_active"
    ]
    goal_type: Literal["lose", "maintain", "gain"]
    goal_weight_kg: Optional[FiniteFloat] = Field(default=None, ge=30, le=300)
    goal_rate_kg_per_week: Optional[FiniteFloat] = Field(default=None, gt=0, le=1)
    diet_style: Literal[
        "balanced", "high_protein", "lower_carb", "vegetarian", "vegan"
    ]
    safety_flags: list[
        Literal["pregnancy_breastfeeding", "eating_disorder_history"]
    ] = Field(default_factory=list)
    # Optional manual target overrides on the reveal screen. Missing fields
    # are filled from the calculated plan; the stored source becomes "custom".
    targets: Optional[GoalsIn] = None


class MealCreate(BaseModel):
    model_config = ConfigDict(populate_by_name=True)

    date: str = Field(validation_alias="date")
    time: str = Field(validation_alias="time")
    meal_name: str = Field(validation_alias=NAME_ALIAS)
    quantity: MealNumeric
    unit: str
    calories: MealNumeric
    protein: Optional[MealNumeric] = None
    carbs: Optional[MealNumeric] = None
    fat: Optional[MealNumeric] = None
    fiber: Optional[MealNumeric] = None
    sugar: Optional[MealNumeric] = None
    notes: Optional[str] = None

    @field_validator("date")
    @classmethod
    def _validate_date(cls, v):
        return _check_date(v)

    @field_validator("time")
    @classmethod
    def _validate_time(cls, v):
        return _check_time(v)

    @field_validator("meal_name", "unit")
    @classmethod
    def _validate_non_blank(cls, v):
        return _check_non_blank(v)

    @field_validator("notes")
    @classmethod
    def _validate_notes(cls, v):
        return None if v is None else _check_no_nul(v)

    @field_validator("quantity")
    @classmethod
    def _validate_quantity(cls, v):
        return _check_positive(v)

    @field_validator("calories", "protein", "carbs", "fat", "fiber", "sugar")
    @classmethod
    def _validate_non_negative(cls, v):
        return _check_non_negative(v)


class MealUpdate(BaseModel):
    """Partial update: every field optional, but anything actually sent is
    validated. The Express backend validated nothing on PUT — this fixes that."""

    model_config = ConfigDict(populate_by_name=True)

    date: Optional[str] = Field(default=None, validation_alias="date")
    time: Optional[str] = Field(default=None, validation_alias="time")
    meal_name: Optional[str] = Field(default=None, validation_alias=NAME_ALIAS)
    quantity: Optional[MealNumeric] = None
    unit: Optional[str] = None
    calories: Optional[MealNumeric] = None
    protein: Optional[MealNumeric] = None
    carbs: Optional[MealNumeric] = None
    fat: Optional[MealNumeric] = None
    fiber: Optional[MealNumeric] = None
    sugar: Optional[MealNumeric] = None
    notes: Optional[str] = None

    @field_validator("date")
    @classmethod
    def _validate_date(cls, v):
        return None if v is None else _check_date(v)

    @field_validator("time")
    @classmethod
    def _validate_time(cls, v):
        return None if v is None else _check_time(v)

    @field_validator("meal_name", "unit")
    @classmethod
    def _validate_non_blank(cls, v):
        return None if v is None else _check_non_blank(v)

    @field_validator("notes")
    @classmethod
    def _validate_notes(cls, v):
        return None if v is None else _check_no_nul(v)

    @field_validator("quantity")
    @classmethod
    def _validate_quantity(cls, v):
        return None if v is None else _check_positive(v)

    @field_validator("calories", "protein", "carbs", "fat", "fiber", "sugar")
    @classmethod
    def _validate_non_negative(cls, v):
        return _check_non_negative(v)

    @model_validator(mode="after")
    def _reject_explicit_nulls(self):
        # Omitting a required column leaves it unchanged; sending it as null
        # would violate a NOT NULL constraint and surface as a 500.
        for name in self.model_fields_set:
            if name not in NULLABLE_FIELDS and getattr(self, name) is None:
                raise ValueError(f"{name} may be omitted but must not be null")
        return self


# --- Recipes (B4) -----------------------------------------------------------
#
# A recipe is a reusable meal template built from `foods` rows (not hand-entered
# macros), so its macros are computed and scale with the ingredient grams. These
# are storage-sanity bounds, not diet advice: one ingredient over 100 kg or a
# recipe with more than 100 lines is a typo, not a meal. `servings` is how many
# servings the summed ingredient totals represent (> 0).
RECIPE_NAME_MAX = 200
RECIPE_DESCRIPTION_MAX = 2000
RECIPE_SERVINGS_MAX = 1000.0
INGREDIENT_GRAMS_MAX = 100_000.0  # 100 kg
MAX_RECIPE_INGREDIENTS = 100

RecipeServings = Annotated[float, Field(allow_inf_nan=False, gt=0, le=RECIPE_SERVINGS_MAX)]
IngredientGrams = Annotated[float, Field(allow_inf_nan=False, gt=0, le=INGREDIENT_GRAMS_MAX)]
# `foods.id` is a bigint identity, but no realistic food database approaches
# the int32 range; bounding the wire value to int32 matches every other integer
# field here and keeps an oversized id a clean 422 rather than a DB-error 500.
FoodId = Annotated[int, Field(ge=1, le=INT32_MAX)]


class IngredientIn(BaseModel):
    """One ingredient line. Ordering is the LIST order — the server writes
    `position` from the index, so a client never sends (or needs) a position."""

    model_config = ConfigDict(extra="forbid")

    food_id: FoodId
    grams: IngredientGrams


class RecipeCreate(BaseModel):
    """POST /api/v1/recipes (private) and POST /api/v1/admin/recipes (global)."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=RECIPE_NAME_MAX)
    description: Optional[str] = Field(default=None, max_length=RECIPE_DESCRIPTION_MAX)
    servings: RecipeServings
    # 1..100 ingredients per recipe. The list order defines `position`.
    ingredients: list[IngredientIn] = Field(
        min_length=1, max_length=MAX_RECIPE_INGREDIENTS
    )

    @field_validator("name")
    @classmethod
    def _validate_name(cls, v):
        return _check_non_blank(v)

    @field_validator("description")
    @classmethod
    def _validate_description(cls, v):
        return None if v is None else _check_no_nul(v)


class RecipeUpdate(BaseModel):
    """PUT /api/v1/recipes/{id} (own private) and
    PUT /api/v1/admin/recipes/{id} (global).

    Partial update: omitted fields stay unchanged. Sending `ingredients`
    REPLACES the whole ingredient list; omitting it leaves the list untouched.
    `description` may be explicitly nulled to clear it; the other fields may be
    omitted but not null.
    """

    model_config = ConfigDict(extra="forbid")

    name: Optional[str] = Field(default=None, min_length=1, max_length=RECIPE_NAME_MAX)
    description: Optional[str] = Field(default=None, max_length=RECIPE_DESCRIPTION_MAX)
    servings: Optional[RecipeServings] = None
    ingredients: Optional[list[IngredientIn]] = Field(
        default=None, min_length=1, max_length=MAX_RECIPE_INGREDIENTS
    )

    @field_validator("name")
    @classmethod
    def _validate_name(cls, v):
        return None if v is None else _check_non_blank(v)

    @field_validator("description")
    @classmethod
    def _validate_description(cls, v):
        return None if v is None else _check_no_nul(v)

    @model_validator(mode="after")
    def _reject_explicit_nulls(self):
        for name in self.model_fields_set:
            if name != "description" and getattr(self, name) is None:
                raise ValueError(f"{name} may be omitted but must not be null")
        return self


class RecipeMacros(BaseModel):
    """Computed macros. `calories` is kcal; protein/carbs/fat are grams."""

    calories: float
    protein: float
    carbs: float
    fat: float


class RecipeIngredientOut(BaseModel):
    """One ingredient line plus the macros a client needs to render it WITHOUT
    a second `/foods/{id}` call.

    * ``per_100g`` — the food's stored macros, per 100 g (2 dp).
    * ``macros`` — this line's contribution: ``per_100g * grams / 100`` (2 dp).

    ``macros`` is computed from the UNROUNDED food macros and grams, so summing
    the lines matches the recipe ``totals`` up to per-line 2-dp rounding.
    """

    id: int
    food_id: int
    food_description: str
    grams: float
    position: int
    per_100g: RecipeMacros
    macros: RecipeMacros


class RecipeLogIn(BaseModel):
    """POST /api/v1/recipes/{id}/log — snapshot a recipe into the diary.

    `date`/`time` are validated exactly like a meal create, and `servings`
    shares the recipe bound (finite, > 0, ≤ 1 000).
    """

    model_config = ConfigDict(extra="forbid")

    date: str = Field(validation_alias="date")
    time: str = Field(validation_alias="time")
    servings: RecipeServings

    @field_validator("date")
    @classmethod
    def _validate_date(cls, v):
        return _check_date(v)

    @field_validator("time")
    @classmethod
    def _validate_time(cls, v):
        return _check_time(v)


class RecipeOut(BaseModel):
    """The wire shape of a recipe. `is_global` is true for a shared/admin-owned
    recipe (no owner) and false for a caller's private recipe. The owner id is
    deliberately not exposed: a global recipe has none, and a private recipe is
    only ever visible to its owner."""

    id: int
    name: str
    description: Optional[str]
    servings: float
    is_global: bool
    ingredients: list[RecipeIngredientOut]
    totals: RecipeMacros
    per_serving: RecipeMacros
    created_at: str
    updated_at: str


class RecipeListOut(BaseModel):
    total: int
    items: list[RecipeOut]
    pagination: dict


class TokenOut(BaseModel):
    access_token: str
    token_type: str = "bearer"
    expires_in: int
    user: dict


class ErrorDetail(BaseModel):
    code: str
    message: str
    details: dict = {}
