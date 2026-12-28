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
    StrictBool,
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


NOTES_MAX = 2000


def _check_notes(value: str) -> str:
    if len(value) > NOTES_MAX:
        raise ValueError(f"notes must be at most {NOTES_MAX} characters")
    return _check_no_nul(value)


# Free-text query-string value. A NUL byte cannot be stored in Postgres `text`
# and, bound straight into a query (e.g. the `fold(%s)` lookup behind food /
# template search), raises a driver DataError that surfaces as a 500. Annotating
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


def _check_v1_text(value: str) -> str:
    """Name or unit of a flat v1 meal: the header-name bound of the v2 shape."""
    if len(value) > MEAL_NAME_MAX:
        raise ValueError(f"must be at most {MEAL_NAME_MAX} characters")
    return _check_non_blank(value)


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


class AccountDeleteIn(BaseModel):
    """POST /api/v1/me/delete body: the re-auth proof and nothing else."""

    model_config = ConfigDict(extra="forbid")

    current_password: str = Field(min_length=1)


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
    # The app can show the code step. Apps from before it existed do not send
    # this, and are told to update instead of being left on a dead end.
    email_code: bool = False
    language: Optional[str] = Field(default=None, max_length=35)


class SignupCredentialsIn(BaseModel):
    """POST /registration/resend: the password proves who is asking."""

    model_config = ConfigDict(extra="forbid")

    username: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=1)
    language: Optional[str] = Field(default=None, max_length=35)


EmailCode = Annotated[str, Field(pattern=r"^[0-9]{6}$")]


class SignupConfirmIn(BaseModel):
    """POST /registration/confirm."""

    model_config = ConfigDict(extra="forbid")

    username: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=1)
    code: EmailCode


class PasswordResetIn(BaseModel):
    """POST /password-reset. The answer never depends on the address."""

    model_config = ConfigDict(extra="forbid")

    email: str = Field(min_length=1, max_length=254)
    language: Optional[str] = Field(default=None, max_length=35)


class PasswordResetConfirmIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    email: str = Field(min_length=1, max_length=254)
    code: EmailCode
    new_password: str = Field(min_length=1)


class EmailChangeIn(BaseModel):
    """POST /me/email: a new or first address, with the current password."""

    model_config = ConfigDict(extra="forbid")

    email: str = Field(min_length=1, max_length=254)
    current_password: str = Field(min_length=1)
    language: Optional[str] = Field(default=None, max_length=35)


class EmailCodeIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    code: EmailCode


RegistrationApproval = Literal["automatic", "manual"]


class RegistrationStatusOut(BaseModel):
    """`GET /api/v1/registration/status` — and the admin GET/POST response.

    The status route is public, so it answers what a sign-up form needs and
    nothing else: is registration open, and does a new account need approval? No
    actor, no timestamp, no reason. Always served, whether the switch is on or off.
    """

    enabled: bool
    approval: RegistrationApproval


class PublicRegistrationStatusOut(RegistrationStatusOut):
    """The public answer adds what the sign-up and sign-in screens must offer."""

    email_verification: bool
    password_reset: bool


class RegistrationToggleIn(BaseModel):
    """POST /api/v1/admin/registration — the admin's desired state.

    Omitted/typed-wrong `enabled` is a 422; the router then persists the value
    and audits the change. `approval` may be omitted (older clients do): the mode
    then stays as it is.
    """

    enabled: bool
    approval: Optional[RegistrationApproval] = None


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
    """`max_private_recipes` override for the B4 template quota (the column
    name predates the P6a rename and is part of the admin wire contract). The field is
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
    color_theme: Optional[Literal[
        "garden", "lagoon", "ocean", "midnight", "aurora", "orchid", "rose",
        "ember", "honey", "forest", "mint", "mocha", "graphite",
    ]] = None
    # Strict: "yes" or 1 is a client bug, not a preference.
    pure_black: Optional[StrictBool] = None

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
ONBOARDING_SAFETY_FLAGS = (
    "pregnancy_breastfeeding", "eating_disorder_history", "not_disclosed",
)


class HealthConsentIn(BaseModel):
    """POST /me/health-consent: the version of the consent text that was shown."""

    model_config = ConfigDict(extra="forbid")

    version: str = Field(min_length=1, max_length=20)


class OnboardingIn(BaseModel):
    """Profile + goal input for onboarding completion, update and preview.

    ``age`` is the wizard's input; the server stores ``birth_year`` so the
    estimate does not go stale as years pass. ``recomp`` is deliberately not a
    permitted ``goal_type`` in v1 even though the DB constraint reserves it.
    """

    model_config = ConfigDict(extra="forbid")

    sex: Literal["female", "male"]
    # Storage sanity only. The 18+ rule is the profile domain's, so that an older
    # client gets its readable message instead of a generic validation error.
    age: int = Field(ge=1, le=100)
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
        Literal["pregnancy_breastfeeding", "eating_disorder_history", "not_disclosed"]
    ] = Field(default_factory=list)
    # Optional manual target overrides on the reveal screen. Missing fields
    # are filled from the calculated plan; the stored source becomes "custom".
    targets: Optional[GoalsIn] = None


class MealCreate(BaseModel):
    """POST /meals **v1 body** (the shape installed APKs send).

    P6a compatibility shim: this shape stays accepted for one release and is
    stored as a header + ONE meal_item, with the flat columns mirrored
    (docs/STACK.md §4 "Meals v2 / compat matrix"). A body carrying `items`
    is the v2 shape (MealCreateV2) and is REJECTED here so the router's
    union dispatch can never half-validate a composite meal.
    """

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

    @model_validator(mode="before")
    @classmethod
    def _reject_v2_items(cls, data):
        if isinstance(data, dict) and "items" in data:
            raise ValueError(
                "a body with `items` is the v2 meal shape (it needs no "
                "meal_name/quantity/unit/calories)"
            )
        return data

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
        return _check_v1_text(v)

    @field_validator("notes")
    @classmethod
    def _validate_notes(cls, v):
        return None if v is None else _check_notes(v)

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

    @field_validator("meal_name")
    @classmethod
    def _validate_non_blank(cls, v):
        return None if v is None else _check_v1_text(v)

    @field_validator("unit")
    @classmethod
    def _validate_unit_sentinel_ok(cls, v):
        # '' is the client's "no unit" sentinel (N1, see _validate_quantity);
        # whitespace-only junk stays a 422.
        if v == "":
            return v
        return None if v is None else _check_v1_text(v)

    @field_validator("notes")
    @classmethod
    def _validate_notes(cls, v):
        return None if v is None else _check_notes(v)

    @field_validator("quantity")
    @classmethod
    def _validate_quantity(cls, v):
        # N1 (review round): the installed client re-sends its WHOLE row model
        # on PUT, and a composite row reads back into its parser with the
        # defaults quantity=0 / unit='' (app/lib/domain/models/meal.dart
        # fromJson). Those sentinels are ACCEPTED here and mean "omit": the
        # domain then recomputes the mirrors from the meal's items
        # (aggregate.update_meal), so mixed-version editing a composite row
        # works instead of dead-ending in a 422. Explicit positive values
        # keep the unchanged v1 semantics; negatives stay invalid.
        return v

    @field_validator("calories", "protein", "carbs", "fat", "fiber", "sugar")
    @classmethod
    def _validate_non_negative(cls, v):
        return _check_non_negative(v)

    @model_validator(mode="before")
    @classmethod
    def _reject_v2_items(cls, data):
        # Same union-dispatch guard as MealCreate: item edits ride PATCH
        # (MealPatch), the v1 PUT surface is flat-only.
        if isinstance(data, dict) and "items" in data:
            raise ValueError("item edits use the v2 PATCH surface (MealPatch)")
        return data

    @model_validator(mode="after")
    def _reject_explicit_nulls(self):
        # Omitting a required column leaves it unchanged; sending it as null
        # would violate a NOT NULL constraint and surface as a 500.
        for name in self.model_fields_set:
            if name not in NULLABLE_FIELDS and getattr(self, name) is None:
                raise ValueError(f"{name} may be omitted but must not be null")
        return self


# --- Meals v2: composite items (P6a, plan §2) --------------------------------
#
# A v2 meal is a header + ordered items; the SERVER owns every number that
# reaches history: catalog items are re-read from `foods` at write time (client
# macros on a catalog item are IGNORED, never trusted), free-text items carry
# client-provided per-100 macros flagged origin='manual'. Totals are computed
# server-side with the existing rounding rule (unrounded per-line
# macro*grams/100, sum, round(·,2) — docs/STACK.md §4).
#
# Bounds are storage sanity, pinned equal to the 0011 CHECK by a test:
# grams rides the meal_items.grams CHECK (0, 5000]; 50 lines is far past any
# real composed meal; labels/units are display text.
MEAL_ITEM_GRAMS_MAX = 5000.0
MAX_MEAL_ITEMS = 50
MEAL_ITEM_LABEL_MAX = 200
MEAL_ITEM_UNIT_MAX = 40
MEAL_NAME_MAX = 200  # header `name` (the legacy meal_name mirror column)

# `foods.id` is a bigint identity, but no realistic food database approaches
# the int32 range; bounding the wire value to int32 matches every other integer
# field here and keeps an oversized id a clean 422 rather than a DB-error 500.
# (Defined at the numeric boundary because BOTH surfaces need it: the v2 meal
# item and the template ingredient.)
FoodId = Annotated[int, Field(ge=1, le=INT32_MAX)]

MealItemGrams = Annotated[float, Field(allow_inf_nan=False, gt=0, le=MEAL_ITEM_GRAMS_MAX)]

# The only units a CATALOG item may carry (its snapshot is per-100 g/ml —
# models.MealItemIn enforces, aggregate.CATALOG_UNITS mirrors, tests pin all
# three plus the 0011 CHECK text equal). Free-text/legacy lines keep the
# arbitrary-unit vocabulary.
CATALOG_UNITS = ("g", "ml")


class MealItemIn(BaseModel):
    """One v2 item line.

    * ``food_id`` set → catalog item: the server snapshots that food's
      per-100 macros and display name; ``label``/``calories``/… sent here are
      ignored (the snapshot-not-trusted rule, pinned by tests). The catalog
      row's macros are per 100 g/ml, so a catalog item's ``unit`` is LIMITED
      to exactly those two (default 'g'); any other unit text is a 422 —
      accepting it would silently mislabel per-100-g macros as per-100-of-
      something-else (review B2). Arbitrary legacy units stay READ-ONLY wire
      values on backfilled/v1-shim lines (their food_id is NULL).
    * ``food_id`` absent → free-text item: ``label`` is REQUIRED and the
      caller's per-100 macros are taken verbatim, flagged origin='manual'.
      Free-text units stay free text ('szt.', 'cup'…): the CALLER defines the
      unit, so "per 100 of it" is an honest statement of the snapshot.
    ``macros`` are PER 100 `unit`s (the diary's snapshot convention), not the
    line total.
    """

    model_config = ConfigDict(extra="forbid")

    food_id: Optional[FoodId] = None
    label: Optional[str] = None
    grams: MealItemGrams = Field(
        description=(
            "Amount eaten, in `unit`s. Scales the per-100 macros: "
            "line total = value * grams / 100."
        )
    )
    unit: Optional[str] = None
    calories: Optional[MealNumeric] = Field(
        default=None,
        description=(
            "Calories (kcal) PER 100 units, NOT the total for the portion; "
            "`grams` scales it. Ignored when `food_id` is set."
        ),
    )
    protein: Optional[MealNumeric] = Field(
        default=None,
        description=(
            "Protein (g) PER 100 units, NOT the total for the portion; "
            "`grams` scales it. Ignored when `food_id` is set."
        ),
    )
    carbs: Optional[MealNumeric] = Field(
        default=None,
        description=(
            "Carbohydrates (g) PER 100 units, NOT the total for the portion; "
            "`grams` scales it. Ignored when `food_id` is set."
        ),
    )
    fat: Optional[MealNumeric] = Field(
        default=None,
        description=(
            "Fat (g) PER 100 units, NOT the total for the portion; "
            "`grams` scales it. Ignored when `food_id` is set."
        ),
    )
    fiber: Optional[MealNumeric] = Field(
        default=None,
        description=(
            "Fiber (g) PER 100 units, NOT the total for the portion; "
            "`grams` scales it. Ignored when `food_id` is set."
        ),
    )
    sugar: Optional[MealNumeric] = Field(
        default=None,
        description=(
            "Sugar (g) PER 100 units, NOT the total for the portion; "
            "`grams` scales it. Ignored when `food_id` is set."
        ),
    )

    @field_validator("label")
    @classmethod
    def _validate_label(cls, v):
        if v is None:
            return None
        if len(v) > MEAL_ITEM_LABEL_MAX:
            raise ValueError(f"label must be at most {MEAL_ITEM_LABEL_MAX} characters")
        return _check_non_blank(v)

    @field_validator("unit")
    @classmethod
    def _validate_unit(cls, v, info):
        if v is None:
            # the absent default is 'g' — a legal catalog unit either way
            return None
        if len(v) > MEAL_ITEM_UNIT_MAX:
            raise ValueError(f"unit must be at most {MEAL_ITEM_UNIT_MAX} characters")
        v = _check_non_blank(v)
        # B2 (review round): the foods row's macros are per 100 g OR per 100
        # ml and nothing else — a catalog line may claim no other unit; the
        # snapshot convention (and the whole read math) stays honest. Raised
        # from the FIELD validator so the 422 error locates on `unit`.
        if info.data.get("food_id") is not None and v not in CATALOG_UNITS:
            raise ValueError(
                "a catalog item (with food_id) must use unit 'g' or 'ml' — "
                "the product's macros are per 100 g/ml"
            )
        return v

    @model_validator(mode="after")
    def _free_text_requires_label_and_calories(self):
        if self.food_id is None:
            if not self.label:
                raise ValueError("a free-text item needs a label")
            if self.calories is None:
                raise ValueError("a free-text item needs per-100 macros (calories)")
        return self


class MealCreateV2(BaseModel):
    """POST /meals **v2 body**: {date, time?, name?, notes?, items[1..50]}.

    `time` omitted → the server's current time (meal_type re-derives from it,
    the rule is unchanged); `name` omitted → the first item's label (the
    header meal_name mirror stays NOT NULL — every write maintains it)."""

    model_config = ConfigDict(extra="forbid")

    date: str
    time: Optional[str] = None
    name: Optional[str] = None
    notes: Optional[str] = None
    items: list[MealItemIn] = Field(min_length=1, max_length=MAX_MEAL_ITEMS)

    @field_validator("date")
    @classmethod
    def _validate_date(cls, v):
        return _check_date(v)

    @field_validator("time")
    @classmethod
    def _validate_time(cls, v):
        return None if v is None else _check_time(v)

    @field_validator("name")
    @classmethod
    def _validate_name(cls, v):
        if v is None:
            return None
        if len(v) > MEAL_NAME_MAX:
            raise ValueError(f"name must be at most {MEAL_NAME_MAX} characters")
        return _check_non_blank(v)

    @field_validator("notes")
    @classmethod
    def _validate_notes(cls, v):
        return None if v is None else _check_notes(v)


class MealPatch(BaseModel):
    """PATCH /meals/{id} — v2 header edit + FULL items[] replace.

    Sending `items` replaces the whole list (positional, the template-lines
    rule); omitting it leaves the items untouched. An EMPTY items list is a
    422: a meal without lines is not a meal (consistent with the pre-P6 NOT
    NULL single-line semantics). `notes` may be explicitly nulled; the other
    fields may be omitted but not null."""

    model_config = ConfigDict(extra="forbid")

    date: Optional[str] = None
    time: Optional[str] = None
    name: Optional[str] = None
    notes: Optional[str] = None
    items: Optional[list[MealItemIn]] = Field(
        default=None, min_length=1, max_length=MAX_MEAL_ITEMS
    )

    @field_validator("date")
    @classmethod
    def _validate_date(cls, v):
        return None if v is None else _check_date(v)

    @field_validator("time")
    @classmethod
    def _validate_time(cls, v):
        return None if v is None else _check_time(v)

    @field_validator("name")
    @classmethod
    def _validate_name(cls, v):
        if v is None:
            return None
        if len(v) > MEAL_NAME_MAX:
            raise ValueError(f"name must be at most {MEAL_NAME_MAX} characters")
        return _check_non_blank(v)

    @field_validator("notes")
    @classmethod
    def _validate_notes(cls, v):
        if v is None:
            return None
        return _check_no_nul(v)

    @model_validator(mode="after")
    def _reject_explicit_nulls(self):
        for name in self.model_fields_set:
            if name != "notes" and getattr(self, name) is None:
                raise ValueError(f"{name} may be omitted but must not be null")
        return self


class MealRelogIn(BaseModel):
    """POST /meals/{id}/relog — server-side copy of the meal's items into a
    new header. `date` omitted → today (server clock); the new time is the
    server's current time so the meal_type re-derives. Snapshots are carried
    verbatim (history is immutable); notes are per-day and NOT copied."""

    model_config = ConfigDict(extra="forbid")

    date: Optional[str] = None

    @field_validator("date")
    @classmethod
    def _validate_date(cls, v):
        return None if v is None else _check_date(v)


# --- Custom foods (P6a) -------------------------------------------------------
#
# POST /foods: the user's own free-text product. Lands as
# foods(source='custom', origin_data.created_by = user id) + a food_texts row
# in the caller's language. Only API-written custom rows carry created_by —
# the visibility rule (docs/STACK.md §4/§6a) treats a custom row WITHOUT a
# created_by stamp as shared catalog content (the 0010 legacy-Sample cohort
# is exactly that: rows the pre-P6 search already showed to everyone).

CUSTOM_FOOD_NAME_MAX = 200
CUSTOM_FOOD_BRAND_MAX = 120
CUSTOM_FOOD_PORTION_LABEL_MAX = 80
CUSTOM_FOOD_PORTION_GRAMS_MAX = 5000.0
CustomPortionGrams = Annotated[
    float, Field(allow_inf_nan=False, gt=0, le=CUSTOM_FOOD_PORTION_GRAMS_MAX)
]


class CustomFoodPortionIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    label: str = Field(min_length=1, max_length=CUSTOM_FOOD_PORTION_LABEL_MAX)
    grams: Optional[CustomPortionGrams] = None

    @field_validator("label")
    @classmethod
    def _validate_label(cls, v):
        return _check_non_blank(v)


class CustomFoodIn(BaseModel):
    """POST /foods body: name + per-100 g macros (calories REQUIRED, the rest
    optional) + optional brand line and one portion shortcut."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=CUSTOM_FOOD_NAME_MAX)
    calories: MealNumeric
    protein: Optional[MealNumeric] = None
    carbs: Optional[MealNumeric] = None
    fat: Optional[MealNumeric] = None
    fiber: Optional[MealNumeric] = None
    sugar: Optional[MealNumeric] = None
    brand: Optional[str] = Field(default=None, max_length=CUSTOM_FOOD_BRAND_MAX)
    portion: Optional[CustomFoodPortionIn] = None

    @field_validator("name", "brand")
    @classmethod
    def _validate_text(cls, v):
        return None if v is None else _check_non_blank(v)

    @field_validator("calories", "protein", "carbs", "fat", "fiber", "sugar")
    @classmethod
    def _validate_non_negative(cls, v):
        return _check_non_negative(v)


# --- Templates (B4 recipes, renamed by P6a) ----------------------------------
#
# A template is a reusable meal container built from `foods` rows (not
# hand-entered macros), so its macros are computed and scale with the ingredient
# grams. These are storage-sanity bounds, not diet advice: one ingredient over
# 100 kg or a template with more than 100 lines is a typo, not a meal.
# `servings` is how many servings the summed ingredient totals represent (> 0).
# The JSON keys are the frozen B4 wire (the word "recipe" survives ONLY inside
# the deprecated /recipes alias surface and the users.max_private_recipes
# quota column); the class names speak the new vocabulary.
TEMPLATE_NAME_MAX = 200
TEMPLATE_DESCRIPTION_MAX = 2000
TEMPLATE_SERVINGS_MAX = 1000.0
INGREDIENT_GRAMS_MAX = 100_000.0  # 100 kg
MAX_TEMPLATE_INGREDIENTS = 100

TemplateServings = Annotated[float, Field(allow_inf_nan=False, gt=0, le=TEMPLATE_SERVINGS_MAX)]
IngredientGrams = Annotated[float, Field(allow_inf_nan=False, gt=0, le=INGREDIENT_GRAMS_MAX)]
class IngredientIn(BaseModel):
    """One ingredient line. Ordering is the LIST order — the server writes
    `position` from the index, so a client never sends (or needs) a position."""

    model_config = ConfigDict(extra="forbid")

    food_id: FoodId
    grams: IngredientGrams


class TemplateCreate(BaseModel):
    """POST /api/v1/templates (private) and POST /api/v1/admin/templates
    (global; the /recipes alias paths are served for one release)."""

    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=TEMPLATE_NAME_MAX)
    description: Optional[str] = Field(default=None, max_length=TEMPLATE_DESCRIPTION_MAX)
    servings: TemplateServings
    # 1..100 ingredients per template. The list order defines `position`.
    ingredients: list[IngredientIn] = Field(
        min_length=1, max_length=MAX_TEMPLATE_INGREDIENTS
    )

    @field_validator("name")
    @classmethod
    def _validate_name(cls, v):
        return _check_non_blank(v)

    @field_validator("description")
    @classmethod
    def _validate_description(cls, v):
        return None if v is None else _check_notes(v)


class TemplateUpdate(BaseModel):
    """PUT /api/v1/templates/{id} (own private) and
    PUT /api/v1/admin/templates/{id} (global).

    Partial update: omitted fields stay unchanged. Sending `ingredients`
    REPLACES the whole ingredient list; omitting it leaves the list untouched.
    `description` may be explicitly nulled to clear it; the other fields may be
    omitted but not null.
    """

    model_config = ConfigDict(extra="forbid")

    name: Optional[str] = Field(default=None, min_length=1, max_length=TEMPLATE_NAME_MAX)
    description: Optional[str] = Field(default=None, max_length=TEMPLATE_DESCRIPTION_MAX)
    servings: Optional[TemplateServings] = None
    ingredients: Optional[list[IngredientIn]] = Field(
        default=None, min_length=1, max_length=MAX_TEMPLATE_INGREDIENTS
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


class TemplateMacros(BaseModel):
    """Computed macros. `calories` is kcal; protein/carbs/fat are grams."""

    calories: float
    protein: float
    carbs: float
    fat: float


class TemplateIngredientOut(BaseModel):
    """One ingredient line plus the macros a client needs to render it WITHOUT
    a second `/foods/{id}` call.

    * ``per_100g`` — the food's stored macros, per 100 g (2 dp).
    * ``macros`` — this line's contribution: ``per_100g * grams / 100`` (2 dp).

    ``macros`` is computed from the UNROUNDED food macros and grams, so summing
    the lines matches the template ``totals`` up to per-line 2-dp rounding.
    """

    id: int
    food_id: int
    food_description: str
    grams: float
    position: int
    per_100g: TemplateMacros
    macros: TemplateMacros


class TemplateLogIn(BaseModel):
    """POST /api/v1/templates/{id}/log — snapshot a template into the diary.

    `date`/`time` are validated exactly like a meal create, and `servings`
    shares the template bound (finite, > 0, ≤ 1 000).
    """

    model_config = ConfigDict(extra="forbid")

    date: str = Field(validation_alias="date")
    time: str = Field(validation_alias="time")
    servings: TemplateServings

    @field_validator("date")
    @classmethod
    def _validate_date(cls, v):
        return _check_date(v)

    @field_validator("time")
    @classmethod
    def _validate_time(cls, v):
        return _check_time(v)


class TemplateOut(BaseModel):
    """The wire shape of a template. `is_global` is true for a shared/admin-owned
    template (no owner) and false for a caller's private one. The owner id is
    deliberately not exposed: a global template has none, and a private template is
    only ever visible to its owner."""

    id: int
    name: str
    description: Optional[str]
    servings: float
    is_global: bool
    ingredients: list[TemplateIngredientOut]
    totals: TemplateMacros
    per_serving: TemplateMacros
    created_at: str
    updated_at: str


class TemplateListOut(BaseModel):
    total: int
    items: list[TemplateOut]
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
