import re
from datetime import datetime
from typing import Optional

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

# Columns that are genuinely nullable, so an explicit null on update is legal.
NULLABLE_FIELDS = {"protein", "carbs", "fat", "fiber", "sugar", "notes"}

# `meal_name` is canonical; `mealName` is accepted as an alias because the
# pre-migration Express API used camelCase and existing clients still send it.
# New clients must send `meal_name`.
NAME_ALIAS = AliasChoices("meal_name", "mealName")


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


def _check_positive(value: float) -> float:
    if value <= 0:
        raise ValueError("quantity must be greater than 0")
    return value


def _check_non_negative(value: Optional[float]) -> Optional[float]:
    if value is not None and value < 0:
        raise ValueError("must be greater than or equal to 0")
    return value


class LoginIn(BaseModel):
    username: str
    password: str


class MealCreate(BaseModel):
    model_config = ConfigDict(populate_by_name=True)

    date: str = Field(validation_alias="date")
    time: str = Field(validation_alias="time")
    meal_name: str = Field(validation_alias=NAME_ALIAS)
    quantity: float
    unit: str
    calories: float
    protein: Optional[float] = None
    carbs: Optional[float] = None
    fat: Optional[float] = None
    fiber: Optional[float] = None
    sugar: Optional[float] = None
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
    quantity: Optional[float] = None
    unit: Optional[str] = None
    calories: Optional[float] = None
    protein: Optional[float] = None
    carbs: Optional[float] = None
    fat: Optional[float] = None
    fiber: Optional[float] = None
    sugar: Optional[float] = None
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
