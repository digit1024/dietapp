"""User-settings domain — goals + preferences (B3).

Pure business logic like aggregate.py / foods.py / users.py: async functions
that take an open connection plus plain values and return plain dicts.
Nothing here imports FastAPI; ``routers/settings.py`` owns the HTTP shape.

Tenancy and the admin invariant (docs/STACK.md §5):

* Every function takes the authenticated requester's ``user_id`` and touches
  ONLY that user's ``user_settings`` row. There is no "any user" variant and
  no admin path: settings exist exclusively under ``/api/v1/me/settings``, so
  no route — admin included — can address another user's settings. This
  module is never imported by ``users.py`` or ``routers/admin.py``.
* GET lazily creates the row when it is somehow missing (one-statement
  upsert), so a first settings read can never 500. Every account-creation
  path already inserts a row at birth (``users.create_user``,
  ``db.ensure_admin_user``); this is the belt-and-braces path behind it.

Update merge semantics (mirrored in the PUT handler's OpenAPI description and
docs/STACK.md §4):

* ``goals`` patch: field-level merge — provided fields replace, omitted
  fields stay unchanged. Any effective goal change also marks
  ``goals_source = 'custom'`` in the same UPDATE (manual edits are not
  calculated provenance and must be distinguishable before recalculation).
* ``preferences`` patch: shallow merge into the stored JSONB via Postgres
  ``||``, so sending one key never wipes another. Keys cannot be removed,
  only overwritten.
* Omitted sections are untouched; a body carrying neither section is a pure
  read (``updated_at`` is NOT bumped).

Canonical defaults live HERE (the server) since B3 — not in the Flutter
client: a NULL goal column (what account creation leaves behind) reads back
as ``DEFAULT_GOALS``, and preferences read back as the stored keys overlaid
on ``DEFAULT_PREFERENCES``.
"""

from datetime import datetime

from psycopg.types.json import Jsonb

# Reused rather than duplicated: iso() is the project's single temporal wire
# format (users.py imports it the same way).
from .aggregate import iso

# Whitelist of writable goal columns. The UPDATE SET clause is built from this
# tuple only, so a caller-supplied key can never become an SQL identifier
# (the same rule aggregate.MEAL_COLUMNS enforces for meals).
GOAL_FIELDS = (
    "calorie_goal",
    "protein_goal",
    "carbs_goal",
    "fat_goal",
    "fiber_goal",
    "sugar_goal",
)

# Canonical server-side defaults. The first four match the Flutter client's
# historical device-local defaults exactly, so nothing visibly changes for
# existing users. fiber/sugar use the FDA daily values (28 g / 50 g): the
# client does not expose those goals yet, and a defensible neutral target
# beats 0 (which would read as "no fiber wanted").
DEFAULT_GOALS = {
    "calorie_goal": 2000.0,
    "protein_goal": 150.0,
    "carbs_goal": 200.0,
    "fat_goal": 65.0,
    "fiber_goal": 28.0,
    "sugar_goal": 50.0,
}

# Allowlist for the preferences JSONB: enumerated keys -> permitted values.
# The HTTP boundary (models.PreferencesIn, extra="forbid" + Literals) rejects
# anything else with a 422 BEFORE it reaches this module; the filter here is
# the second gate that makes "arbitrary client JSON sinks into JSONB"
# structurally impossible even for a future non-HTTP caller. A test pins the
# two vocabularies together, so extending preferences is a deliberate
# one-commit code change in both files — never a migration.
PREFERENCE_ENUMS = {
    "language": ("en", "pl"),
    "theme_mode": ("light", "dark", "system"),
    "units": ("metric", "imperial"),
    # app/lib/core/theme/color_theme.dart; a test compares the two lists.
    "color_theme": (
        "garden", "lagoon", "ocean", "midnight", "aurora", "orchid", "rose",
        "ember", "honey", "forest", "mint", "mocha", "graphite",
    ),
}

PREFERENCE_BOOLS = ("pure_black",)

# Non-enumerated preferences: key -> inclusive integer range.
# week_start_day is the ISO-8601 weekday: 1 = Monday … 7 = Sunday (Python's
# date.isoweekday() and Dart's DateTime.weekday agree on this).
PREFERENCE_INT_RANGES = {"week_start_day": (1, 7)}

DEFAULT_PREFERENCES = {
    "language": "en",
    "theme_mode": "system",
    "units": "metric",
    "week_start_day": 1,
    "color_theme": "garden",
    "pure_black": False,
}


def _known_preference(key) -> bool:
    return (
        key in PREFERENCE_ENUMS
        or key in PREFERENCE_INT_RANGES
        or key in PREFERENCE_BOOLS
    )


def _settings_dict(row) -> dict:
    """Row -> wire dict ``{goals, preferences, updated_at}``.

    NULL goal columns read back as the canonical defaults; preferences read
    back as the stored keys (validated at write time) overlaid on the
    defaults, so a client always sees every known key. A preferences column
    holding a non-object JSON scalar (only possible via direct DB access —
    the API cannot write one) degrades to the defaults instead of failing.
    """
    stored = row["preferences"] if isinstance(row["preferences"], dict) else {}
    return {
        "goals": {
            field: DEFAULT_GOALS[field] if row[field] is None else row[field]
            for field in GOAL_FIELDS
        },
        "preferences": {**DEFAULT_PREFERENCES, **stored},
        "updated_at": (
            iso(row["updated_at"]) if isinstance(row["updated_at"], datetime)
            else row["updated_at"]
        ),
    }


async def _ensure_row(conn, user_id: int) -> dict:
    """The user's settings row, lazily created with column defaults.

    The common path is one PK SELECT (no row rewrite on reads). When the row
    is somehow missing — every account-creation path inserts one at birth, so
    this is belt-and-braces — a single-statement upsert creates it: the
    DO UPDATE branch is a no-op self-assignment (needed only because ON
    CONFLICT DO NOTHING would not RETURN the existing row), so racing
    first-readers serialise on the primary key and both get a row — no
    duplicate, no deadlock, no 500. A read never bumps updated_at.
    """
    cur = await conn.execute(
        "SELECT * FROM user_settings WHERE user_id = %s", (user_id,)
    )
    row = await cur.fetchone()
    if row is not None:
        return row
    cur = await conn.execute(
        "INSERT INTO user_settings (user_id) VALUES (%s)"
        " ON CONFLICT (user_id) DO UPDATE SET user_id = EXCLUDED.user_id"
        " RETURNING *",
        (user_id,),
    )
    return await cur.fetchone()


async def get_settings(conn, user_id: int) -> dict:
    """The caller's OWN settings. Never None, never another user's row."""
    return _settings_dict(await _ensure_row(conn, user_id))


async def update_settings(conn, user_id: int, *, goals: dict | None = None,
                          preferences: dict | None = None) -> dict:
    """Merge a validated patch into the caller's row; return the new settings.

    ``goals``/``preferences`` carry only the keys the client actually sent
    (``model_dump(exclude_unset=True)``) and are already validated at the HTTP
    boundary; the whitelists below are the SQL-identifier guard and the second
    allowlist gate. Values of ``None`` are skipped rather than stored: on this
    surface "leave unchanged" is omission, and explicit nulls are rejected by
    the pydantic models before they get here.

    An empty effective patch issues no UPDATE at all, so a no-op PUT does not
    bump ``updated_at``. A non-empty goals patch also records
    ``goals_source = 'custom'`` in the same statement.
    """
    row = await _ensure_row(conn, user_id)
    assignments: list[str] = []
    params: list = []
    goals_changed = False

    for field in GOAL_FIELDS:
        if goals and goals.get(field) is not None:
            assignments.append(f"{field} = %s")
            params.append(float(goals[field]))
            goals_changed = True

    if goals_changed:
        # A manual goals edit is custom provenance: the bundle must be able to
        # warn before a recalculation silently overwrites it. Same UPDATE, so
        # the values and their source can never commit apart.
        assignments.append("goals_source = 'custom'")

    if preferences:
        patch = {
            key: value
            for key, value in preferences.items()
            if _known_preference(key) and value is not None
        }
        if patch:
            # Shallow merge in SQL (jsonb || jsonb), evaluated against the
            # row's CURRENT value under the row lock: stored keys the patch
            # does not mention survive, patch keys win, and two concurrent
            # preference writers cannot lose each other's whole document.
            assignments.append("preferences = COALESCE(preferences, '{}'::jsonb) || %s")
            params.append(Jsonb(patch))

    if not assignments:
        return _settings_dict(row)

    assignments.append("updated_at = now()")
    cur = await conn.execute(
        f"UPDATE user_settings SET {', '.join(assignments)}"
        " WHERE user_id = %s RETURNING *",
        params + [user_id],
    )
    return _settings_dict(await cur.fetchone())
