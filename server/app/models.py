import math
import re
from datetime import datetime
from typing import Annotated, Literal, Optional

from pydantic import (
    AliasChoices,
    BaseModel,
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
MealNumeric = Annotated[float, Field(allow_inf_nan=False, le=MEAL_NUMERIC_MAX)]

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


def _check_non_blank(value: str) -> str:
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


class RegisterIn(BaseModel):
    """POST /api/v1/register — only served when REGISTRATION_ENABLED is true
    (docs/REGISTRATION.md). `captcha_token` is the client half of the captcha
    EXTENSION POINT; users.verify_captcha currently accepts everything."""

    username: str = Field(pattern=USERNAME_RE.pattern)
    password: str = Field(min_length=1)
    email: Optional[str] = Field(default=None, max_length=254, pattern=EMAIL_RE.pattern)
    captcha_token: Optional[str] = None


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


class TokenOut(BaseModel):
    access_token: str
    token_type: str = "bearer"
    expires_in: int
    user: dict


class ErrorDetail(BaseModel):
    code: str
    message: str
    details: dict = {}
