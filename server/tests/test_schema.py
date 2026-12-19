"""Schema, migration, and pool-plumbing guarantees.

Covers what the endpoint tests cannot see: Alembic runs cleanly from empty
(and is idempotent), everything lands in the configured schema — never
public — the pool pins search_path and statement_timeout on every connection,
and the schema decisions (users seeding, meals.user_id, the 0007 food product
split — foods UNIQUE(source, source_id) + food_texts UNIQUE(food_id, lang)
replacing (fdc_id, language) — JSONB columns, required indexes) hold.
"""

import os
from urllib.parse import urlsplit, urlunsplit

import psycopg
import pytest
from conftest import (
    DB_SCHEMA,
    TEST_DATABASE_URL,
    _with_dbname,
    sample_meal,
    seed_foods,
    sync_conn,
)
from psycopg import sql as pg_sql

from app.config import Settings, get_settings
from app.db import (
    EXIT_PRIVILEGES,
    _current_revision,
    _head_revision,
    close_pool,
    init_pool,
    run_migrations,
)

EPHEMERAL_DB = f"dietapp_mig_probe_{os.getpid()}"
EPHEMERAL_SCHEMA = "probe_schema"
APP_TABLES = (
    "users", "meals", "user_settings", "foods", "admin_audit_log",
    # 0012 (P6a): renamed from recipes / recipe_ingredients (pure rename).
    "templates", "template_items", "personal_access_tokens", "user_profile",
    # 0006: persisted runtime switches (admin registration override).
    "app_runtime_flags",
    # 0011 (P6a): composite meal items (history-frozen per-100 snapshots).
    "meal_items",
    # 0007: OFF product schema (foods was rebuilt in place; these are new).
    "food_texts", "product_markets", "scan_misses", "import_runs",
    # 0009 (P4a): category-synonym search aliases.
    "search_aliases",
)


@pytest.fixture
def ephemeral_db():
    """A throwaway database for from-empty migration runs."""
    admin_url = _with_dbname(TEST_DATABASE_URL, "postgres")

    def _admin(sqltext: str):
        with psycopg.connect(admin_url, autocommit=True) as conn:
            conn.execute(pg_sql.SQL(sqltext).format(pg_sql.Identifier(EPHEMERAL_DB)))

    _admin("DROP DATABASE IF EXISTS {} WITH (FORCE)")
    _admin("CREATE DATABASE {}")
    try:
        yield _with_dbname(TEST_DATABASE_URL, EPHEMERAL_DB)
    finally:
        _admin("DROP DATABASE IF EXISTS {} WITH (FORCE)")


def _all_tables(url: str):
    with psycopg.connect(url, autocommit=True) as conn:
        rows = conn.execute(
            "SELECT table_schema, table_name FROM information_schema.tables"
            " WHERE table_schema NOT IN ('pg_catalog', 'information_schema')"
        ).fetchall()
    return {(r[0], r[1]) for r in rows}


def test_migrations_from_empty_create_everything_in_the_configured_schema(ephemeral_db):
    # A non-default schema name proves DB_SCHEMA configurability end to end.
    settings = Settings(database_url=ephemeral_db, db_schema=EPHEMERAL_SCHEMA)
    assert _current_revision(settings) is None

    run_migrations(settings)

    assert _current_revision(settings) == _head_revision(settings)
    tables = _all_tables(ephemeral_db)
    for name in (*APP_TABLES, "alembic_version"):
        assert (EPHEMERAL_SCHEMA, name) in tables, name
    # The app must never write to public — on a shared production instance
    # that is another project's namespace.
    assert not any(schema == "public" for schema, _ in tables)

    with psycopg.connect(ephemeral_db, autocommit=True) as conn:
        ext = {
            r[0]
            for r in conn.execute(
                "SELECT e.extname FROM pg_extension e"
                " JOIN pg_namespace n ON n.oid = e.extnamespace"
                " WHERE n.nspname = %s",
                (EPHEMERAL_SCHEMA,),
            ).fetchall()
        }
        fold = conn.execute("SELECT probe_schema.fold('Mięso')").fetchone()[0]
    assert {"pg_trgm", "unaccent"} <= ext
    assert fold == "mieso"


def test_runtime_flags_are_seeded_from_the_env_default(ephemeral_db):
    """0006 persists the env default as the initial `registration_enabled` row.

    REGISTRATION_ENABLED is only the startup seed; every resolver (status route,
    admin route, flag-gated /register) reads the row afterwards, so a fresh
    install must actually store it.
    """
    settings = Settings(database_url=ephemeral_db, db_schema=EPHEMERAL_SCHEMA)
    run_migrations(settings)

    with psycopg.connect(ephemeral_db, autocommit=True) as conn:
        conn.execute(pg_sql.SQL("SET search_path TO {}, public").format(
            pg_sql.Identifier(EPHEMERAL_SCHEMA)))
        row = conn.execute(
            "SELECT value, updated_by_user_id FROM app_runtime_flags"
            " WHERE key = 'registration_enabled'"
        ).fetchone()

    assert row is not None
    assert row[0] == get_settings().registration_enabled
    # A seeded row has no acting admin: it was not toggled by an admin session.
    assert row[1] is None


def test_migrations_are_idempotent_and_downgradeable(ephemeral_db):
    settings = Settings(database_url=ephemeral_db, db_schema=EPHEMERAL_SCHEMA)
    run_migrations(settings)
    before = _all_tables(ephemeral_db)

    # Second run is a no-op (the startup fast path + alembic's own check).
    run_migrations(settings)
    assert _all_tables(ephemeral_db) == before

    from alembic import command

    from app.db import _alembic_config

    command.downgrade(_alembic_config(settings), "base")
    after_down = _all_tables(ephemeral_db)
    assert not any(name in APP_TABLES for _, name in after_down)

    run_migrations(settings)
    assert _all_tables(ephemeral_db) == before


def test_onboarding_backfill_grandfathers_only_pre_existing_rows(ephemeral_db):
    """0005 backfills rows that exist AT MIGRATION TIME and nothing else."""
    from alembic import command

    from app.db import _alembic_config

    settings = Settings(database_url=ephemeral_db, db_schema=EPHEMERAL_SCHEMA)
    command.upgrade(_alembic_config(settings), "0004")

    with psycopg.connect(ephemeral_db, autocommit=True) as conn:
        conn.execute(pg_sql.SQL("SET search_path TO {}, public").format(
            pg_sql.Identifier(EPHEMERAL_SCHEMA)))
        conn.execute(
            "INSERT INTO users (username, password_hash) VALUES ('olduser', 'x')"
        )

    command.upgrade(_alembic_config(settings), "head")

    with psycopg.connect(ephemeral_db, autocommit=True) as conn:
        conn.execute(pg_sql.SQL("SET search_path TO {}, public").format(
            pg_sql.Identifier(EPHEMERAL_SCHEMA)))
        old = conn.execute(
            "SELECT onboarding_completed_at, onboarding_version FROM users"
            " WHERE username = 'olduser'"
        ).fetchone()
        assert old[0] is not None
        assert old[1] == 0
        # A row created AFTER the migration starts pending, not grandfathered.
        conn.execute(
            "INSERT INTO users (username, password_hash) VALUES ('newuser', 'x')"
        )
        new = conn.execute(
            "SELECT onboarding_completed_at, onboarding_version FROM users"
            " WHERE username = 'newuser'"
        ).fetchone()
        assert new == (None, 0)


def test_app_tables_live_in_configured_schema_not_public():
    # Same guarantee, on the session test database the app actually runs on.
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT table_name, table_schema FROM information_schema.tables"
            " WHERE table_name = ANY(%s)",
            (list(APP_TABLES),),
        ).fetchall()
    assert {r["table_name"]: r["table_schema"] for r in rows} == {
        name: DB_SCHEMA for name in APP_TABLES
    }


@pytest.mark.anyio
async def test_pool_connections_pin_search_path_and_statement_timeout():
    settings = get_settings()
    pool = await init_pool(settings)
    try:
        async with pool.connection() as conn:
            cur = await conn.execute("SELECT current_schema() AS s")
            assert (await cur.fetchone())["s"] == settings.db_schema
            cur = await conn.execute("SHOW statement_timeout")
            assert (await cur.fetchone())["statement_timeout"] == "30s"
    finally:
        await close_pool()


def test_startup_seeds_exactly_one_admin_user(client):
    with sync_conn() as conn:
        rows = conn.execute("SELECT username, role, status FROM users").fetchall()
    assert rows == [{"username": "admin", "role": "admin", "status": "active"}]


def test_meals_are_attributed_to_the_requesting_user_and_user_id_stays_internal(client, auth):
    r = client.post("/api/v1/meals", headers=auth, json=sample_meal())
    assert r.status_code == 201
    assert "user_id" not in r.json()  # wire contract unchanged
    with sync_conn() as conn:
        meal = conn.execute("SELECT user_id FROM meals").fetchone()
        admin = conn.execute("SELECT id FROM users WHERE username = 'admin'").fetchone()
    # B2: attribution is the AUTHENTICATED request user (here: the admin,
    # because that is who the `auth` fixture logs in as).
    assert meal["user_id"] == admin["id"]


def test_admin_audit_log_table_shape(client):
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT column_name, is_nullable, data_type FROM information_schema.columns"
            " WHERE table_schema = %s AND table_name = 'admin_audit_log'",
            (DB_SCHEMA,),
        ).fetchall()
    cols = {r["column_name"]: r for r in rows}
    assert set(cols) == {
        "id", "actor_user_id", "action", "target_user_id", "detail", "created_at",
    }
    assert cols["action"]["is_nullable"] == "NO"
    # Nullable FKs: audit history outlives a deleted actor/target account.
    assert cols["actor_user_id"]["is_nullable"] == "YES"
    assert cols["target_user_id"]["is_nullable"] == "YES"
    assert cols["created_at"]["data_type"] == "timestamp with time zone"


def _columns(table: str) -> dict:
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT column_name, is_nullable, data_type FROM information_schema.columns"
            " WHERE table_schema = %s AND table_name = %s",
            (DB_SCHEMA, table),
        ).fetchall()
    return {r["column_name"]: r for r in rows}


def _constraints(table: str) -> dict:
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT c.conname, c.contype, c.confdeltype"
            " FROM pg_constraint c"
            " JOIN pg_class t ON t.oid = c.conrelid"
            " JOIN pg_namespace n ON n.oid = t.relnamespace"
            " WHERE n.nspname = %s AND t.relname = %s",
            (DB_SCHEMA, table),
        ).fetchall()
    return {r["conname"]: r for r in rows}


def test_templates_table_shape(client):
    cols = _columns("templates")
    assert set(cols) == {
        "id", "owner_id", "name", "description", "servings",
        "created_by", "created_at", "updated_at",
    }
    # NULL owner_id = the global/shared library; non-NULL = a private recipe.
    assert cols["owner_id"]["is_nullable"] == "YES"
    assert cols["name"]["is_nullable"] == "NO"
    assert cols["servings"]["is_nullable"] == "NO"
    assert cols["servings"]["data_type"] == "double precision"

    constraints = _constraints("templates")
    # Deleting an owner removes their private templates; deleting the creating
    # admin keeps global-library history (created_by → NULL). 0012 renamed the
    # objects; the semantics (confdeltype) SURVIVED the rename — that survival
    # is what this re-pinned test now proves.
    assert constraints["templates_owner_id_fkey"]["confdeltype"] == "c"
    assert constraints["templates_created_by_fkey"]["confdeltype"] == "n"
    assert "ck_templates_servings_positive" in constraints


def test_template_items_table_shape(client):
    cols = _columns("template_items")
    assert set(cols) == {"id", "template_id", "food_id", "grams", "position"}
    for name in ("template_id", "food_id", "grams", "position"):
        assert cols[name]["is_nullable"] == "NO"
    assert cols["grams"]["data_type"] == "double precision"

    constraints = _constraints("template_items")
    assert constraints["template_items_template_id_fkey"]["confdeltype"] == "c"
    assert "ck_template_items_grams_positive" in constraints


def test_meal_items_table_shape(client):
    """0011 contract: line fields, the grams CHECK band, the snapshot object
    CHECK, and the two FK flavours (meal CASCADE / food SET NULL)."""
    cols = _columns("meal_items")
    assert set(cols) == {
        "id", "meal_id", "position", "food_id", "label", "grams", "unit",
        "macro_snapshot", "created_at",
    }
    for name in ("meal_id", "position", "label", "grams", "unit",
                 "macro_snapshot", "created_at"):
        assert cols[name]["is_nullable"] == "NO", name
    assert cols["food_id"]["is_nullable"] == "YES"
    assert cols["grams"]["data_type"] == "double precision"
    assert cols["macro_snapshot"]["data_type"] == "jsonb"
    assert cols["created_at"]["data_type"] == "timestamp with time zone"

    constraints = _constraints("meal_items")
    assert constraints["meal_items_meal_id_fkey"]["confdeltype"] == "c"
    assert constraints["meal_items_food_id_fkey"]["confdeltype"] == "n"
    assert "ck_meal_items_grams" in constraints
    assert "ck_meal_items_snapshot_object" in constraints

    # The deprecated mirrors: quantity/unit turned NULLABLE (a multi-item v2
    # header has no single mirror); meal_name + calories stayed NOT NULL —
    # every write path maintains them for the v1 wire (compat matrix).
    meal_cols = _columns("meals")
    assert meal_cols["quantity"]["is_nullable"] == "YES"
    assert meal_cols["unit"]["is_nullable"] == "YES"
    assert meal_cols["meal_name"]["is_nullable"] == "NO"
    assert meal_cols["calories"]["is_nullable"] == "NO"


def test_personal_access_tokens_table_shape(client):
    cols = _columns("personal_access_tokens")
    assert set(cols) == {
        "id", "user_id", "name", "token_prefix", "token_hash", "scopes",
        "created_at", "last_used_at", "expires_at", "revoked_at",
    }
    for name in ("user_id", "name", "token_prefix", "token_hash", "scopes", "created_at"):
        assert cols[name]["is_nullable"] == "NO", name
    # v1 reserves expiry/usage/revocation: all nullable.
    for name in ("last_used_at", "expires_at", "revoked_at"):
        assert cols[name]["is_nullable"] == "YES", name
    assert cols["created_at"]["data_type"] == "timestamp with time zone"

    constraints = _constraints("personal_access_tokens")
    # A deleted account takes its credentials with it.
    assert constraints["personal_access_tokens_user_id_fkey"]["confdeltype"] == "c"
    assert constraints["personal_access_tokens_token_hash_key"]["contype"] == "u"

    with sync_conn() as conn:
        indexes = {
            r["indexname"]
            for r in conn.execute(
                "SELECT indexname FROM pg_indexes"
                " WHERE schemaname = %s AND tablename = 'personal_access_tokens'",
                (DB_SCHEMA,),
            ).fetchall()
        }
    assert {
        "ix_personal_access_tokens_user",
        "ix_personal_access_tokens_prefix",
    } <= indexes


def test_meals_user_id_is_not_null(client):
    with pytest.raises(psycopg.errors.NotNullViolation), sync_conn() as conn:
        conn.execute(
            "INSERT INTO meals (date, time, meal_name, quantity, unit, calories)"
            " VALUES ('2024-01-15', '12:30', 'orphan', 1, 'serving', 10)"
        )


def test_users_table_carries_the_b2_columns(client):
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT column_name, is_nullable FROM information_schema.columns"
            " WHERE table_schema = %s AND table_name = 'users'",
            (DB_SCHEMA,),
        ).fetchall()
    cols = {r["column_name"] for r in rows}
    assert {
        "id", "username", "email", "password_hash", "role", "status",
        "max_private_recipes", "created_at", "updated_at",
        "approved_at", "approved_by", "suspended_at", "suspension_reason",
        "onboarding_completed_at", "onboarding_version",
    } <= cols


def test_user_settings_table_exists_for_b3(client):
    with sync_conn() as conn:
        cols = {
            r["column_name"]
            for r in conn.execute(
                "SELECT column_name FROM information_schema.columns"
                " WHERE table_schema = %s AND table_name = 'user_settings'",
                (DB_SCHEMA,),
            ).fetchall()
        }
    assert {
        "user_id", "calorie_goal", "protein_goal", "carbs_goal",
        "fat_goal", "fiber_goal", "sugar_goal", "preferences", "goals_source",
    } <= cols


def test_user_profile_table_shape(client):
    cols = _columns("user_profile")
    assert set(cols) == {
        "user_id", "sex", "birth_year", "height_cm", "weight_kg",
        "activity_level", "goal_type", "plan_mode", "goal_weight_kg",
        "goal_rate_kg_per_week", "diet_style", "safety_flags",
        "safety_updated_at", "plan_formula_version",
        "personalize_prompt_dismissed_at", "created_at", "updated_at",
    }
    for name in ("user_id", "sex", "birth_year", "height_cm", "weight_kg",
                 "activity_level", "goal_type", "plan_mode", "diet_style",
                 "safety_flags", "plan_formula_version", "created_at", "updated_at"):
        assert cols[name]["is_nullable"] == "NO", name
    for name in ("goal_weight_kg", "goal_rate_kg_per_week",
                 "safety_updated_at", "personalize_prompt_dismissed_at"):
        assert cols[name]["is_nullable"] == "YES", name
    assert cols["height_cm"]["data_type"] == "double precision"
    assert cols["safety_flags"]["data_type"] == "ARRAY"

    constraints = _constraints("user_profile")
    assert constraints["user_profile_user_id_fkey"]["confdeltype"] == "c"
    for name in (
        "ck_user_profile_sex", "ck_user_profile_birth_year",
        "ck_user_profile_height", "ck_user_profile_weight",
        "ck_user_profile_activity", "ck_user_profile_goal_type",
        "ck_user_profile_plan_mode", "ck_user_profile_goal_weight",
        "ck_user_profile_goal_rate", "ck_user_profile_goal_shape",
        "ck_user_profile_diet_style", "ck_user_profile_safety_flags",
    ):
        assert name in constraints, name


def test_user_profile_goal_shape_is_enforced_in_the_database(client):
    """A lose row without both goal fields would make the read-time plan 500."""
    with sync_conn() as conn:
        admin = conn.execute(
            "SELECT id FROM users WHERE username = 'admin'"
        ).fetchone()
    with pytest.raises(psycopg.errors.CheckViolation), sync_conn() as conn:
        conn.execute(
            "INSERT INTO user_profile (user_id, sex, birth_year, height_cm,"
            " weight_kg, activity_level, goal_type, plan_mode, diet_style)"
            " VALUES (%s, 'female', 1994, 168, 72, 'light', 'lose', 'lose',"
            " 'balanced')",
            (admin["id"],),
        )


def test_user_profile_allows_reserved_recomp_value(client):
    """recomp is reserved in the DB vocabulary even though the v1 API rejects it."""
    with sync_conn() as conn:
        admin = conn.execute(
            "SELECT id FROM users WHERE username = 'admin'"
        ).fetchone()
        row = conn.execute(
            "INSERT INTO user_profile (user_id, sex, birth_year, height_cm,"
            " weight_kg, activity_level, goal_type, plan_mode, diet_style)"
            " VALUES (%s, 'female', 1994, 168, 72, 'light', 'recomp', 'recomp',"
            " 'balanced') RETURNING goal_type, plan_mode, goal_weight_kg,"
            " goal_rate_kg_per_week",
            (admin["id"],),
        ).fetchone()
    assert row["goal_type"] == "recomp"
    assert row["plan_mode"] == "recomp"
    assert row["goal_weight_kg"] is None
    assert row["goal_rate_kg_per_week"] is None


def test_food_language_defaults_to_en(client):
    """0007 moved the language tag to ``food_texts.lang`` — the DB default
    keeps the legacy ``foods.language NOT NULL DEFAULT 'en'`` behaviour for
    any writer that omits it."""
    [food_id] = seed_foods([{"fdc_id": 7001, "description": "Language default probe"}])
    with sync_conn() as conn:
        seeded = conn.execute(
            "SELECT lang FROM food_texts WHERE food_id = %s", (food_id,)
        ).fetchone()
        # A bare product (no seed_foods language mapping) + a text row inserted
        # WITHOUT lang: the column default must fill 'en', like the old table.
        custom = conn.execute(
            "INSERT INTO foods (source, source_id) VALUES ('custom', 'lang-probe')"
            " RETURNING id"
        ).fetchone()
        bare = conn.execute(
            "INSERT INTO food_texts (food_id, name) VALUES (%s, 'Probe text')"
            " RETURNING lang",
            (custom["id"],),
        ).fetchone()
    assert seeded["lang"] == "en"
    assert bare["lang"] == "en"


def test_fdc_id_is_unique_per_language(client):
    """Post-0007 the invariants split: foods UNIQUE(source, source_id) makes a
    product unique, and food_texts UNIQUE(food_id, lang) is what the legacy
    UNIQUE(fdc_id, language) enforced — one text row per language, never two."""
    [en_id] = seed_foods([{"fdc_id": 7002, "description": "English row"}])
    # Same fdc_id in another language is legal by design: it merges into the
    # SAME product (0007 groups translations) and contributes a second text
    # row — the successor of the old per-language foods row.
    [pl_id] = seed_foods([{"fdc_id": 7002, "description": "Wiersz polski", "language": "pl"}])
    assert pl_id == en_id
    with sync_conn() as conn:
        langs = {
            r["lang"]
            for r in conn.execute(
                "SELECT lang FROM food_texts WHERE food_id = %s", (en_id,)
            ).fetchall()
        }
    assert langs == {"en", "pl"}
    # Same fdc_id in the SAME language still violates uniqueness (now on
    # uq_food_texts_food_id_lang rather than uq_foods_fdc_id_language).
    with pytest.raises(psycopg.errors.UniqueViolation):
        seed_foods([{"fdc_id": 7002, "description": "Duplicate en row"}])


def test_foods_source_source_id_is_unique(client):
    """foods UNIQUE(source, source_id): two sources may reuse an id, the same
    source may not."""
    seed_foods([{"fdc_id": 7003, "description": "FDC 7003"}])
    with pytest.raises(psycopg.errors.UniqueViolation):
        seed_foods([{"fdc_id": 7003, "description": "FDC 7003 again"}])
    with sync_conn() as conn:
        conn.execute(
            "INSERT INTO foods (source, source_id) VALUES ('off', '7003')"
        )  # same source_id, different source — legal


def test_json_columns_are_jsonb(client):
    """0007 moved the JSON blobs but not their types: foods.portions and
    foods.origin_data are jsonb. P3b re-pin: the old gate also read the three
    legacy blob columns' types through the foods_legacy view — the view is
    retired with 0008, and the read path now exposes exactly
    ``origin_data->'…'`` (the view's own expressions), so the surviving
    invariant is jsonb-preservation INSIDE origin_data on a real seeded
    product, plus the view's absence from the catalog."""
    types = _columns("foods")
    assert types["portions"]["data_type"] == "jsonb"
    assert types["origin_data"]["data_type"] == "jsonb"
    [food_id] = seed_foods([{
        "fdc_id": 620001,
        "description": "Jsonb probe",
        "all_nutrients": [{"id": 1051, "name": "Water"}],
        "food_portions": [{"id": 9, "amount": 1, "size": "1 cup", "gramWeight": 214.0}],
        "nutrient_conversion_factors": [{"type": ".CalorieConversionFactor"}],
    }])
    with sync_conn() as conn:
        kinds = conn.execute(
            "SELECT jsonb_typeof(origin_data->'all_nutrients') AS a,"
            " jsonb_typeof(origin_data->'food_portions') AS p,"
            " jsonb_typeof(origin_data->'nutrient_conversion_factors') AS n"
            " FROM foods WHERE id = %s",
            (food_id,),
        ).fetchone()
        bridge = conn.execute(
            "SELECT count(*) AS c FROM information_schema.views"
            " WHERE table_schema = %s AND table_name = 'foods_legacy'",
            (DB_SCHEMA,),
        ).fetchone()
    assert kinds == {"a": "array", "p": "array", "n": "array"}
    assert bridge["c"] == 0, "0008 retired the compat view"


def test_meal_temporal_columns_use_native_types(client):
    with sync_conn() as conn:
        rows = conn.execute(
            "SELECT column_name, data_type FROM information_schema.columns"
            " WHERE table_schema = %s AND table_name = 'meals'",
            (DB_SCHEMA,),
        ).fetchall()
    types = {r["column_name"]: r["data_type"] for r in rows}
    assert types["date"] == "date"
    assert types["time"] == "time without time zone"
    assert types["created_at"] == "timestamp with time zone"
    assert types["calories"] == "double precision"


def test_required_indexes_exist(client):
    with sync_conn() as conn:
        names = {
            r["indexname"]
            for r in conn.execute(
                "SELECT indexname FROM pg_indexes WHERE schemaname = %s", (DB_SCHEMA,)
            ).fetchall()
        }
    # 0007: the old foods language/category/description-trigram indexes died
    # with their columns; the searched text now lives on food_texts. P3b
    # (0008): the compat VIEW and its three FDC-only backings (the two partial
    # origin_data expression GINs + the partial ix_foods_source_fdc btree) are
    # retired too — every remaining hot path is covered by the name GIN, the
    # source='off' barcode partial and the (source, source_id) unique key.
    # The recipe FK index finally exists too (0003 lacked it).
    assert {
        "ix_meals_user_date",
        "ix_meals_date",
        "idx_foods_calories",
        "ix_foods_source_id_off",
        "ix_food_texts_name_trgm",
        "ix_food_texts_display_pick",
        "ix_product_markets_country",
        "ix_scan_misses_code",
        "ix_scan_misses_created_at",
        "ix_template_items_food",
        "ix_admin_audit_log_actor",
        "ix_admin_audit_log_target",
        "ix_admin_audit_log_created",
        "ix_templates_owner",
        "ix_template_items_template",
        # 0009 (P4a): the category-alias surfaces tier 0 reads.
        # 0011 (P6a): the meal-item access paths.
        "ix_meal_items_meal",
        "ix_meal_items_food",
        "ix_meal_items_label_trgm",
        "ix_search_aliases_term_trgm",
        "ix_search_aliases_lang",
        "uq_search_aliases_food_id_lang_term",
    } <= names
    for gone in (
        "idx_foods_language",
        "idx_foods_category",
        "ix_foods_description_trgm",
        "ix_foods_category_trgm",
        "ix_foods_scientific_name_trgm",
        # dropped with the foods_legacy view by 0008:
        "ix_foods_source_fdc",
        "ix_foods_category_legacy_trgm",
        "ix_foods_scientific_name_legacy_trgm",
    ):
        assert gone not in names, gone


# ---------------------------------------------------------------------------
# The schema identifier is interpolated into DDL (alembic env.py, both version
# scripts) and into the libpq `options` string, so config.SQL_IDENTIFIER_RE is
# the injection guard for it. Production shares a Postgres instance with another
# project: a hostile or merely malformed DB_SCHEMA must be refused at Settings
# construction, before anything reaches the database.
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("bad", [
    "public; DROP TABLE users",     # statement terminator
    'dietapp"; DROP TABLE users;--',  # quote breakout
    "dietapp'",                     # unbalanced quote
    "diet app",                     # whitespace
    "diet-app",                     # hyphen
    "1dietapp",                     # may not start with a digit
    "",                             # empty
    "dietapp--",                    # line comment
    "dietapp/*x*/",                 # block comment
    "public.dietapp",               # schema-qualified
    "dietapp\n",                    # ONE trailing newline — `$` used to allow it
    "dietapp\n\n",                  # more than one trailing newline
    "dietapp\r\n",                  # CRLF
    "dietapp\nDROP",                # newline + payload
    "*",                             # wildcard
])
def test_db_schema_rejects_anything_that_is_not_a_plain_identifier(bad):
    from pydantic import ValidationError

    with pytest.raises(ValidationError) as excinfo:
        Settings(database_url=TEST_DATABASE_URL, db_schema=bad)
    assert "db_schema" in str(excinfo.value)


@pytest.mark.parametrize("ok", ["dietapp", "a", "_diet", "DietApp2", "app_2026"])
def test_db_schema_accepts_plain_sql_identifiers(ok):
    assert Settings(database_url=TEST_DATABASE_URL, db_schema=ok).db_schema == ok


def test_public_is_a_valid_identifier_so_the_guard_is_shape_only():
    # Honest limitation worth pinning: the regex validates SHAPE, not policy.
    # DB_SCHEMA=public passes validation even though STACK.md §6a says the app
    # must never create anything in public on the shared production instance.
    assert Settings(database_url=TEST_DATABASE_URL, db_schema="public").db_schema == "public"


def test_the_identifier_guard_is_anchored_not_dollar_terminated():
    r"""A single trailing newline must be rejected, and say why.

    Python's `$` also matches immediately before ONE trailing `\n`, so the
    original `^[A-Za-z_][A-Za-z0-9_]*$` accepted `"dietapp\n"`. Nothing
    injectable reaches DDL (every site quotes the identifier or uses
    psycopg.sql.Identifier), but alembic/env.py interpolates it UNQUOTED into
    the libpq startup options string, where a newline is a token separator:
    `-csearch_path=dietapp\n,public` silently drops `public` off the migration
    search_path — exactly when a DBA installed pg_trgm/unaccent there. The
    regex is now anchored with `\A`/`\Z`.
    """
    from app.config import SQL_IDENTIFIER_RE

    assert SQL_IDENTIFIER_RE.pattern.startswith(r"\A"), SQL_IDENTIFIER_RE.pattern
    assert SQL_IDENTIFIER_RE.pattern.endswith(r"\Z"), SQL_IDENTIFIER_RE.pattern
    assert not SQL_IDENTIFIER_RE.match("dietapp\n")
    assert SQL_IDENTIFIER_RE.match("dietapp")


# ---------------------------------------------------------------------------
# The locked-down shared-instance deployment (docs/DEPLOY.md §2): a DBA owns
# the database, pre-creates the app schema, grants only schema-level
# privileges, and does NOT grant CREATE ON DATABASE. This is the production
# target — a shared Postgres that already hosts another project — so it has to
# work, and a privilege failure on it has to say what to grant.
#
# `CREATE SCHEMA IF NOT EXISTS` is NOT privilege-free when the schema already
# exists: Postgres checks CREATE ON DATABASE first. Before alembic/env.py
# probed pg_namespace, this exact deployment could not start at all.
# ---------------------------------------------------------------------------

LOCKDOWN_DB = f"dietapp_lockdown_{os.getpid()}"
LOCKDOWN_ROLE = f"probe_app_role_{os.getpid()}"
LOCKDOWN_PASSWORD = "probe-app-pass"


def _app_role_url() -> str:
    parts = urlsplit(_with_dbname(TEST_DATABASE_URL, LOCKDOWN_DB))
    host = parts.hostname or "localhost"
    port = f":{parts.port}" if parts.port else ""
    return urlunsplit(
        parts._replace(netloc=f"{LOCKDOWN_ROLE}:{LOCKDOWN_PASSWORD}@{host}{port}")
    )


@pytest.fixture
def lockdown_db():
    """Yields a factory building the locked-down scenario and returning the
    app role's DSN. Roles are cluster-wide, so they are named per process and
    dropped again in the teardown."""
    db = pg_sql.Identifier(LOCKDOWN_DB)
    role = pg_sql.Identifier(LOCKDOWN_ROLE)
    schema = pg_sql.Identifier(DB_SCHEMA)

    def _run(url: str, sqltext: str, **ids) -> None:
        with psycopg.connect(url, autocommit=True) as conn:
            conn.execute(pg_sql.SQL(sqltext).format(**ids))

    # Cluster-level statements (CREATE/DROP DATABASE and ROLE) must run against
    # the maintenance database; everything else against the scenario database.
    def _cluster(sqltext: str, **ids) -> None:
        _run(_with_dbname(TEST_DATABASE_URL, "postgres"), sqltext, **ids)

    def _dba(sqltext: str, **ids) -> None:
        # The suite's own superuser connection is the DBA: it owns the database
        # the app role is about to be locked down inside.
        _run(_with_dbname(TEST_DATABASE_URL, LOCKDOWN_DB), sqltext, **ids)

    _cluster("DROP DATABASE IF EXISTS {db} WITH (FORCE)", db=db)
    _cluster("DROP ROLE IF EXISTS {role}", role=role)
    _cluster(
        "CREATE ROLE {role} LOGIN PASSWORD {password}"
        " NOSUPERUSER NOCREATEDB NOCREATEROLE",
        role=role, password=pg_sql.Literal(LOCKDOWN_PASSWORD),
    )

    def build(*, extensions: bool, schema_precreated: bool) -> str:
        # Fresh database per scenario, owned by the DBA, not by the app role.
        _cluster("DROP DATABASE IF EXISTS {db} WITH (FORCE)", db=db)
        _cluster("CREATE DATABASE {db}", db=db)
        # CREATE ON DATABASE is granted to PUBLIC by default, which is exactly
        # the privilege a locked-down instance withdraws.
        _dba("REVOKE CREATE ON DATABASE {db} FROM PUBLIC", db=db)
        _dba("REVOKE CREATE ON DATABASE {db} FROM {role}", db=db, role=role)
        if extensions:
            _dba(
                "CREATE EXTENSION IF NOT EXISTS pg_trgm;"
                " CREATE EXTENSION IF NOT EXISTS unaccent"
            )
        if schema_precreated:
            _dba("CREATE SCHEMA {schema} AUTHORIZATION CURRENT_USER", schema=schema)
            _dba(
                "GRANT USAGE, CREATE ON SCHEMA {schema} TO {role}",
                schema=schema, role=role,
            )
        return _app_role_url()

    try:
        yield build
    finally:
        _cluster("DROP DATABASE IF EXISTS {db} WITH (FORCE)", db=db)
        _cluster("DROP ROLE IF EXISTS {role}", role=role)


def _assert_lockdown_is_real(url: str) -> None:
    """Prove the scenario under test is the one intended. Without this the
    tests below would pass just as happily against a role that CAN create
    things, i.e. while testing nothing."""
    with psycopg.connect(url, autocommit=True) as conn:
        creates, connects, is_super = conn.execute(
            "SELECT has_database_privilege(current_user, current_database(), 'CREATE'),"
            " has_database_privilege(current_user, current_database(), 'CONNECT'),"
            " (SELECT rolsuper FROM pg_roles WHERE rolname = current_user)"
        ).fetchone()
    assert (creates, connects, is_super) == (False, True, False)


def test_preprovisioned_schema_migrates_without_create_on_database(lockdown_db):
    """The documented least-privilege shape must actually start.

    The DBA pre-created the schema and installed both extensions into public;
    the app role has CONNECT and schema-level CREATE and nothing else.
    """
    url = lockdown_db(extensions=True, schema_precreated=True)
    _assert_lockdown_is_real(url)

    settings = Settings(database_url=url, db_schema=DB_SCHEMA)
    assert _current_revision(settings) is None
    run_migrations(settings)
    assert _current_revision(settings) == _head_revision(settings)

    tables = _all_tables(url)
    for name in (*APP_TABLES, "alembic_version"):
        assert (DB_SCHEMA, name) in tables, name
    # Still nothing in public — the other project's namespace is untouched.
    assert not any(schema == "public" for schema, _ in tables)

    # And the trigram search the extensions exist for really works.
    with psycopg.connect(url, autocommit=True) as conn:
        conn.execute(pg_sql.SQL("SET search_path TO {}, public").format(
            pg_sql.Identifier(DB_SCHEMA)))
        assert conn.execute("SELECT fold('Mięso')").fetchone()[0] == "mieso"


def test_missing_extension_privilege_is_an_actionable_message(lockdown_db, capsys):
    """The handler in 0001_initial_schema._ensure_extension used to be dead
    code — env.py always failed earlier. With the schema pre-created the
    migration reaches CREATE EXTENSION, and a trusted extension still needs
    CREATE ON DATABASE, so this path is genuinely reachable in PG 17."""
    url = lockdown_db(extensions=False, schema_precreated=True)
    _assert_lockdown_is_real(url)
    settings = Settings(database_url=url, db_schema=DB_SCHEMA)

    with pytest.raises(SystemExit) as excinfo:
        run_migrations(settings)
    assert excinfo.value.code == EXIT_PRIVILEGES

    err = capsys.readouterr().err
    assert "CREATE EXTENSION IF NOT EXISTS unaccent" in err
    assert LOCKDOWN_ROLE in err, "must name the role to grant"
    assert LOCKDOWN_DB in err, "must name the database to grant on"
    # An operator message, not a debugger's: no traceback, no local file paths,
    # no migration SQL, no driver internals.
    assert "Traceback" not in err
    assert ".py" not in err
    assert "sqlalchemy" not in err.lower()
    assert "psycopg" not in err
    # Nothing half-applied behind the operator's back.
    assert _current_revision(settings) is None


def test_missing_schema_privilege_is_an_actionable_message(lockdown_db, capsys):
    """A role that may not create its own schema gets the exact SQL a DBA
    should run — not a `permission denied for database` traceback."""
    url = lockdown_db(extensions=True, schema_precreated=False)
    _assert_lockdown_is_real(url)
    settings = Settings(database_url=url, db_schema=DB_SCHEMA)

    with pytest.raises(SystemExit) as excinfo:
        run_migrations(settings)
    assert excinfo.value.code == EXIT_PRIVILEGES

    err = capsys.readouterr().err
    assert f'CREATE SCHEMA "{DB_SCHEMA}"' in err
    assert f'GRANT USAGE, CREATE ON SCHEMA "{DB_SCHEMA}" TO "{LOCKDOWN_ROLE}"' in err
    assert f'GRANT CREATE ON DATABASE "{LOCKDOWN_DB}" TO "{LOCKDOWN_ROLE}"' in err
    assert "Traceback" not in err
    assert ".py" not in err
    assert _current_revision(settings) is None
