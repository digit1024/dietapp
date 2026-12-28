"""Profile / onboarding domain (docs/ONBOARDING.md §7).

Pure-ish business logic like ``user_settings.py``: async functions take an open
connection plus plain values and return plain dicts. Nothing here imports
FastAPI; ``routers/profile.py`` owns the HTTP shape and ``routers/errors.py``
translates the domain errors below.

Tenancy: every function takes the authenticated requester's ``user_id`` and
touches ONLY that user's ``user_profile`` / ``user_settings`` rows and the
caller's own account metadata. There is no "any user" variant, no admin path,
and no route — admin included — can address another user's profile. The admin
account list reads only the two completion columns on ``users`` (account
metadata), never this table.

The profile row and the calculated goals are written together with the
completion fields in ONE transaction: a true completion flag with goals still
at the defaults is the worst state the design calls out, so all three writes
succeed or none do.
"""

from datetime import date, datetime

from . import plan, user_settings
from .aggregate import iso
from .users import setup_status


class ProfileError(Exception):
    """Base class for profile-domain failures. Routers translate; never raised
    straight to a client."""


class AlreadyOnboarded(ProfileError):
    pass


class NotOnboarded(ProfileError):
    pass


class InvalidProfile(ProfileError):
    """A cross-field validation failure (direction, pace, BMI, pregnancy…)."""


class HealthConsentRequired(ProfileError):
    """No current consent on file: health data may be neither stored nor used."""


class ConsentVersionMismatch(ProfileError):
    """The client showed another version of the consent text than is current."""


class SafetyOverrideCustomTargets(ProfileError):
    """A safety/minor override cannot be combined with manual targets."""


# The consent text the app shows (GDPR Art. 9) and /privacy describes. Raise it
# only when that text changes in substance: everybody is then asked again. Keep in
# step with `healthConsentVersion` in app/lib/features/consent/health_consent.dart.
HEALTH_CONSENT_VERSION = "1"

# Setting up or editing a health profile is for adults. Profiles stored before the
# rule stay readable (plan.calculate still gives a minor the maintenance plan).
MIN_AGE = 18

NOT_DISCLOSED = "not_disclosed"


def _today(value: date | datetime | None) -> date:
    if value is None:
        return date.today()
    if isinstance(value, datetime):
        return value.date()
    return value


def _profile_dict(row) -> dict:
    """The public profile shape. No user id, no timestamps, no admin fields."""
    return {
        "sex": row["sex"],
        "birth_year": row["birth_year"],
        "height_cm": row["height_cm"],
        "weight_kg": row["weight_kg"],
        "activity_level": row["activity_level"],
        "goal_type": row["goal_type"],
        "plan_mode": row["plan_mode"],
        "goal_weight_kg": row["goal_weight_kg"],
        "goal_rate_kg_per_week": row["goal_rate_kg_per_week"],
        "diet_style": row["diet_style"],
        "safety_flags": list(row["safety_flags"] or []),
        "plan_formula_version": row["plan_formula_version"],
    }


def _plan_for(profile: dict, today: date) -> dict:
    # Recompute from the STORED EFFECTIVE mode, never the intent. A minor who
    # completed a lose goal was stored as plan_mode='maintain' with NULL goal
    # fields; passing goal_type='lose' here would become a rate-less lose plan
    # on the next birthday and raise ValueError (500 on every GET).
    return plan.calculate(
        sex=profile["sex"],
        birth_year=profile["birth_year"],
        height_cm=profile["height_cm"],
        weight_kg=profile["weight_kg"],
        activity_level=profile["activity_level"],
        goal_type=profile["plan_mode"],
        goal_weight_kg=profile["goal_weight_kg"],
        goal_rate_kg_per_week=profile["goal_rate_kg_per_week"],
        diet_style=profile["diet_style"],
        safety_flags=profile["safety_flags"],
        today=today,
    )


def _goals_from_row(row) -> dict:
    if row is None:
        return dict(user_settings.DEFAULT_GOALS)
    return {
        field: (
            user_settings.DEFAULT_GOALS[field]
            if row[field] is None
            else row[field]
        )
        for field in user_settings.GOAL_FIELDS
    }


async def _fetch(conn, user_id: int):
    cur = await conn.execute(
        "SELECT onboarding_completed_at, onboarding_version FROM users"
        " WHERE id = %s",
        (user_id,),
    )
    user_row = await cur.fetchone()
    if user_row is None:
        raise InvalidProfile("user not found")
    cur = await conn.execute(
        "SELECT * FROM user_profile WHERE user_id = %s", (user_id,)
    )
    profile_row = await cur.fetchone()
    cur = await conn.execute(
        "SELECT calorie_goal, protein_goal, carbs_goal, fat_goal, fiber_goal,"
        " sugar_goal, goals_source FROM user_settings WHERE user_id = %s",
        (user_id,),
    )
    settings_row = await cur.fetchone()
    return user_row, profile_row, settings_row, await _consent_row(conn, user_id)


async def _consent_row(conn, user_id: int):
    cur = await conn.execute(
        "SELECT policy_version, granted_at FROM health_consents WHERE user_id = %s",
        (user_id,),
    )
    return await cur.fetchone()


def _consent_dict(row) -> dict:
    return {
        "granted": row is not None and row["policy_version"] == HEALTH_CONSENT_VERSION,
        "version": row["policy_version"] if row else None,
        "granted_at": iso(row["granted_at"]) if row else None,
        "current_version": HEALTH_CONSENT_VERSION,
    }


async def require_consent(conn, user_id: int) -> None:
    if not _consent_dict(await _consent_row(conn, user_id))["granted"]:
        raise HealthConsentRequired("health data consent is required")


def _bundle(user_row, profile_row, settings_row, consent_row, *,
            required: bool, today: date) -> dict:
    completed_at = user_row["onboarding_completed_at"]
    version = user_row["onboarding_version"]
    bundles = {
        "onboarding": {
            "completed_at": (
                iso(completed_at)
                if isinstance(completed_at, datetime)
                else completed_at
            ),
            "version": version,
            "required": required,
            "setup": setup_status(completed_at, version),
        },
        "health_consent": _consent_dict(consent_row),
        "profile": None,
        "plan": None,
    }
    if profile_row is None:
        return bundles

    profile = _profile_dict(profile_row)
    goals = _goals_from_row(settings_row)
    source = settings_row["goals_source"] if settings_row is not None else "default"
    # Recompute BMR/TDEE/rate/date from the stored profile; the GOALS come from
    # user_settings so a custom or default plan is represented faithfully too
    # (a calculated plan is just one of the three sources).
    calculated = _plan_for(profile, today)
    bundles["profile"] = profile
    bundles["plan"] = {
        "goals": goals,
        "source": source,
        "effective_rate_kg_per_week": calculated["effective_rate_kg_per_week"],
        "projected_date": calculated["projected_date"],
        "bmr": calculated["bmr"],
        "tdee": calculated["tdee"],
    }
    return bundles


async def get_bundle(conn, user_id: int, *, required: bool,
                     today: date | datetime | None = None) -> dict:
    """The caller's own onboarding/profile/plan bundle. Never another user's."""
    return _bundle(
        *await _fetch(conn, user_id),
        required=required, today=_today(today),
    )


def _normalise(data: dict, today: date) -> tuple[dict, dict, dict, str]:
    """Cross-field validation + plan computation, shared by every write path
    and by the read-only preview.

    Returns ``(profile_row, plan_dict, goals, goals_source)``. The profile row
    stores the EFFECTIVE plan mode: any safety flag forces
    maintenance, with goal weight/pace cleared, while ``goal_type`` keeps the
    user's stated intent.
    """
    sex = data["sex"]
    age = int(data["age"])
    height_cm = float(data["height_cm"])
    weight_kg = float(data["weight_kg"])
    activity_level = data["activity_level"]
    goal_type = data["goal_type"]
    goal_weight = data.get("goal_weight_kg")
    goal_rate = data.get("goal_rate_kg_per_week")
    diet_style = data["diet_style"]
    targets = data.get("targets")
    flags = sorted(set(data.get("safety_flags") or []))

    if age < MIN_AGE:
        raise InvalidProfile(
            f"You must be {MIN_AGE} or older to set up a health profile"
        )
    if NOT_DISCLOSED in flags and len(flags) > 1:
        raise InvalidProfile("not_disclosed cannot be combined with other safety flags")
    if "pregnancy_breastfeeding" in flags and sex != "female":
        raise InvalidProfile(
            "pregnancy_breastfeeding is only applicable when sex is female"
        )

    # Includes not_disclosed: without an answer a deficit cannot be ruled safe.
    override = bool(flags)
    height_m = height_cm / 100.0

    # An override discards goal weight/pace and forces maintenance, so it is
    # WRONG to reject the discarded values: a flagged underweight user must
    # still be able to complete. Only validate the goal shape when the plan
    # will actually use it.
    if not override:
        if goal_type == "maintain":
            if goal_weight is not None or goal_rate is not None:
                raise InvalidProfile("maintain must not carry a goal weight or pace")
        else:
            if goal_rate is not None:
                allowed = plan.GOAL_RATES.get(goal_type, ())
                if not allowed or goal_rate not in allowed:
                    raise InvalidProfile(
                        f"goal_rate_kg_per_week {goal_rate} is not a permitted"
                        f" preset for goal_type {goal_type}"
                    )
            if goal_weight is None or goal_rate is None:
                raise InvalidProfile(
                    "lose/gain requires goal_weight_kg and goal_rate_kg_per_week"
                )
            goal_bmi = goal_weight / (height_m * height_m)
            if goal_bmi < 18.5:
                raise InvalidProfile(
                    "goal_weight_kg is below a BMI of 18.5 for this height"
                )
            if goal_type == "lose" and goal_weight >= weight_kg:
                raise InvalidProfile(
                    "a lose goal requires goal_weight_kg below weight_kg"
                )
            if goal_type == "gain" and goal_weight <= weight_kg:
                raise InvalidProfile(
                    "a gain goal requires goal_weight_kg above weight_kg"
                )
            if goal_type == "lose":
                current_bmi = weight_kg / (height_m * height_m)
                if current_bmi < 18.5:
                    raise InvalidProfile(
                        "a lose goal is not available below a BMI of 18.5"
                    )

    if targets and override:
        raise SafetyOverrideCustomTargets(
            "custom targets are not available while a safety or age override"
            " applies"
        )

    birth_year = today.year - age
    profile_row = {
        "sex": sex,
        "birth_year": birth_year,
        "height_cm": height_cm,
        "weight_kg": weight_kg,
        "activity_level": activity_level,
        "goal_type": goal_type,
        "plan_mode": "maintain" if override else goal_type,
        "goal_weight_kg": None if override else goal_weight,
        "goal_rate_kg_per_week": None if override else goal_rate,
        "diet_style": diet_style,
        "safety_flags": flags,
        "plan_formula_version": plan.PLAN_FORMULA_VERSION,
    }
    calculated = _plan_for(profile_row, today)
    goals = dict(calculated["goals"])
    source = "calculated"
    if targets:
        for field in user_settings.GOAL_FIELDS:
            value = targets.get(field)
            if value is not None:
                goals[field] = float(value)
        source = "custom"
    return profile_row, calculated, goals, source


def build_preview(data: dict, *, today: date | datetime | None = None) -> dict:
    """Read-only preview for the reveal screen: no writes, same validation."""
    today_date = _today(today)
    profile_row, calculated, goals, source = _normalise(data, today_date)
    plan_dict = {
        "goals": goals,
        "source": source,
        "effective_rate_kg_per_week": calculated["effective_rate_kg_per_week"],
        "projected_date": calculated["projected_date"],
        "bmr": calculated["bmr"],
        "tdee": calculated["tdee"],
    }
    return {"profile": _profile_dict(profile_row), "plan": plan_dict}


async def _upsert_profile(conn, user_id: int, profile: dict, *,
                          mark_safety_updated: bool) -> None:
    insert_safety = "now()" if mark_safety_updated else "NULL"
    await conn.execute(
        f'''
        INSERT INTO user_profile (
            user_id, sex, birth_year, height_cm, weight_kg, activity_level,
            goal_type, plan_mode, goal_weight_kg, goal_rate_kg_per_week,
            diet_style, safety_flags, safety_updated_at, plan_formula_version,
            created_at, updated_at
        ) VALUES (
            %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s,
            {insert_safety}, %s, now(), now()
        )
        ON CONFLICT (user_id) DO UPDATE SET
            sex = EXCLUDED.sex,
            birth_year = EXCLUDED.birth_year,
            height_cm = EXCLUDED.height_cm,
            weight_kg = EXCLUDED.weight_kg,
            activity_level = EXCLUDED.activity_level,
            goal_type = EXCLUDED.goal_type,
            plan_mode = EXCLUDED.plan_mode,
            goal_weight_kg = EXCLUDED.goal_weight_kg,
            goal_rate_kg_per_week = EXCLUDED.goal_rate_kg_per_week,
            diet_style = EXCLUDED.diet_style,
            safety_flags = EXCLUDED.safety_flags,
            safety_updated_at = CASE WHEN %s THEN now()
                                     ELSE user_profile.safety_updated_at END,
            plan_formula_version = EXCLUDED.plan_formula_version,
            updated_at = now()
        ''',
        (
            user_id,
            profile["sex"],
            profile["birth_year"],
            profile["height_cm"],
            profile["weight_kg"],
            profile["activity_level"],
            profile["goal_type"],
            profile["plan_mode"],
            profile["goal_weight_kg"],
            profile["goal_rate_kg_per_week"],
            profile["diet_style"],
            profile["safety_flags"],
            profile["plan_formula_version"],
            mark_safety_updated,
        ),
    )


async def _write_goals(conn, user_id: int, goals: dict, source: str) -> None:
    fields = ", ".join(user_settings.GOAL_FIELDS)
    params = [goals[field] for field in user_settings.GOAL_FIELDS]
    updates = ", ".join(f"{field} = EXCLUDED.{field}" for field in user_settings.GOAL_FIELDS)
    await conn.execute(
        f"INSERT INTO user_settings (user_id, {fields}, goals_source, updated_at)"
        f" VALUES (%s, {', '.join('%s' for _ in user_settings.GOAL_FIELDS)}, %s, now())"
        f" ON CONFLICT (user_id) DO UPDATE SET {updates},"
        " goals_source = EXCLUDED.goals_source, updated_at = now()",
        [user_id, *params, source],
    )


async def complete_onboarding(conn, user_id: int, data: dict, *,
                              today: date | datetime | None = None,
                              required: bool = True) -> dict:
    """Atomically store profile + goals + completion. 409 if already done."""
    today_date = _today(today)
    async with conn.transaction():
        cur = await conn.execute(
            "SELECT onboarding_completed_at FROM users WHERE id = %s FOR UPDATE",
            (user_id,),
        )
        row = await cur.fetchone()
        if row is None:
            raise InvalidProfile("user not found")
        # Under the row lock, which a withdrawal takes too.
        await require_consent(conn, user_id)
        if row["onboarding_completed_at"] is not None:
            raise AlreadyOnboarded("onboarding is already complete")
        profile_row, _calculated, goals, source = _normalise(data, today_date)

        await _upsert_profile(
            conn, user_id, profile_row,
            mark_safety_updated=bool(profile_row["safety_flags"]),
        )
        await _write_goals(conn, user_id, goals, source)
        await conn.execute(
            "UPDATE users SET onboarding_completed_at = now(),"
            " onboarding_version = 1, updated_at = now() WHERE id = %s",
            (user_id,),
        )
    return await get_bundle(conn, user_id, required=required, today=today_date)


async def update_profile(conn, user_id: int, data: dict, *,
                         today: date | datetime | None = None,
                         required: bool = True) -> dict:
    """Recompute profile + goals without touching completion fields."""
    today_date = _today(today)
    async with conn.transaction():
        cur = await conn.execute(
            "SELECT u.onboarding_completed_at, u.onboarding_version, p.safety_flags"
            " FROM users u LEFT JOIN user_profile p ON p.user_id = u.id"
            " WHERE u.id = %s FOR UPDATE OF u",
            (user_id,),
        )
        row = await cur.fetchone()
        if row is None:
            raise InvalidProfile("user not found")
        await require_consent(conn, user_id)
        if row["onboarding_completed_at"] is None:
            raise NotOnboarded("onboarding has not been completed")
        profile_row, _calculated, goals, source = _normalise(data, today_date)
        old_flags = sorted(row["safety_flags"] or [])
        changed = old_flags != profile_row["safety_flags"]

        await _upsert_profile(
            conn, user_id, profile_row, mark_safety_updated=changed,
        )
        await _write_goals(conn, user_id, goals, source)
        # A grandfathered account (timestamp set, version 0) is upgraded to the
        # completed v1 shape by the prefilled personalize flow. Safety/plan
        # edits on an already-v1 account must NOT bump the version.
        if int(row["onboarding_version"] or 0) == 0:
            await conn.execute(
                "UPDATE users SET onboarding_version = 1, updated_at = now()"
                " WHERE id = %s",
                (user_id,),
            )
    return await get_bundle(conn, user_id, required=required, today=today_date)


async def grant_consent(conn, user_id: int, version: str) -> dict:
    """Record explicit consent to the CURRENT text. Agreeing again to the same
    version keeps the original time."""
    if version != HEALTH_CONSENT_VERSION:
        raise ConsentVersionMismatch(HEALTH_CONSENT_VERSION)
    await conn.execute(
        "INSERT INTO health_consents (user_id, policy_version) VALUES (%s, %s)"
        " ON CONFLICT (user_id) DO UPDATE SET policy_version = EXCLUDED.policy_version,"
        " granted_at = now()"
        " WHERE health_consents.policy_version <> EXCLUDED.policy_version",
        (user_id, version),
    )
    return _consent_dict(await _consent_row(conn, user_id))


async def withdraw_consent(conn, user_id: int) -> None:
    """Withdraw consent: the health profile and the targets derived from it go,
    the diary stays. A completed account stays completed, in the same "no profile
    yet" state as a legacy one (version 0), so it is not sent back to setup."""
    async with conn.transaction():
        await conn.execute("SELECT 1 FROM users WHERE id = %s FOR UPDATE", (user_id,))
        await conn.execute("DELETE FROM health_consents WHERE user_id = %s", (user_id,))
        cur = await conn.execute(
            "DELETE FROM user_profile WHERE user_id = %s", (user_id,)
        )
        if cur.rowcount == 0:
            return
        await conn.execute(
            "UPDATE users SET onboarding_version = 0, updated_at = now() WHERE id = %s",
            (user_id,),
        )
        await _write_goals(
            conn, user_id, dict(user_settings.DEFAULT_GOALS), "default"
        )


async def skip_onboarding(conn, user_id: int) -> None:
    """Use the diary without a health profile. Consent must be a free choice, so
    refusing it cannot cost the user the app. Default targets, nothing stored but
    the completion mark; a profile can be added later through update_profile."""
    cur = await conn.execute(
        "UPDATE users SET onboarding_completed_at = now(), onboarding_version = 0,"
        " updated_at = now() WHERE id = %s AND onboarding_completed_at IS NULL",
        (user_id,),
    )
    if cur.rowcount == 0:
        raise AlreadyOnboarded("onboarding is already complete")


async def reset_onboarding(conn, user_id: int) -> None:
    """Clear profile + completion + goals; meals and everything else stay."""
    async with conn.transaction():
        cur = await conn.execute(
            "SELECT onboarding_completed_at FROM users WHERE id = %s FOR UPDATE",
            (user_id,),
        )
        row = await cur.fetchone()
        if row is None:
            raise InvalidProfile("user not found")
        if row["onboarding_completed_at"] is None:
            return

        await conn.execute(
            "DELETE FROM user_profile WHERE user_id = %s", (user_id,)
        )
        await conn.execute(
            "UPDATE users SET onboarding_completed_at = NULL,"
            " onboarding_version = 0, updated_at = now() WHERE id = %s",
            (user_id,),
        )
        await _write_goals(
            conn, user_id, dict(user_settings.DEFAULT_GOALS), "default"
        )
