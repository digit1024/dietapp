# Migrating a legacy `diet.db` into Postgres

The retired Node app kept its data in a SQLite file (`~/diet.db`). The current
deployment stores all data in Postgres. `scripts/migrate_legacy_sqlite.py`
performs the one-time transfer for a **specific user account**:

| Source (SQLite) | Target (Postgres) | Notes |
|---|---|---|
| `diet_diary` | `<schema>.meals` | attributed to one user; fresh ids |
| `foods` | `<schema>.foods` | global reference; idempotent per `(fdc_id, language)` |

Ignored tables: `api_keys`, `pairing_codes`, `foods_fts*`, `sqlite_sequence`.

The `foods.all_nutrients`, `foods.food_portions` and
`foods.nutrient_conversion_factors` columns in the legacy file are
**double-encoded JSON strings** (a JSON string whose content is itself JSON).
The script decodes them into real `jsonb`; a value that is not a JSON object or
array becomes `NULL`.

## What it does to the target user

The script looks up `users.username` (default `digit1024`):

* **exists** — reused; `--user-password` is ignored.
* **missing** — created as `role='user'`, `status='active'` with
  `--user-password`, or with a strong random password printed **once** if no
  password is given. `--no-create-user` turns a missing account into a clean
  error instead.

Meals are attributed to that user, but **legacy meal ids are not preserved** —
Postgres identity assigns new ids, so an existing database that already holds
other users' meals cannot collide. If the user already has meals the run aborts
unless `--force`, which deletes that user's meals first and reports how many
were replaced. Foods are never deleted or altered; `ON CONFLICT
(fdc_id, language) DO NOTHING` makes re-runs a no-op.

## Dry run, then run

A dry run writes nothing (not even the schema): it reports what would be
created, skipped or invalid.

```bash
# From the repo root, against DATABASE_URL / DB_SCHEMA from the environment
# (or server/.env):
python3 scripts/migrate_legacy_sqlite.py --dry-run
python3 scripts/migrate_legacy_sqlite.py --username digit1024
```

Useful flags:

```
--sqlite PATH            legacy SQLite file (default ~/diet.db)
--database-url DSN       target Postgres (default DATABASE_URL/app settings)
--schema NAME            target schema (default DB_SCHEMA)
--username NAME          account that owns the meals (default digit1024)
--user-password VALUE    set only if the account must be created
--no-create-user         abort if the account is missing
--language TAG           foods language (default en)
--no-meals / --no-foods  migrate only one side
--dry-run                report only, write nothing
--force                  delete the user's existing meals before re-inserting
```

The verification report compares source vs migrated/skipped counts, runs a
per-date `SUM(calories)` comparison for the target user over **every** date
(2-dp tolerant), and confirms the foods JSON is real `jsonb` (no double-encoded
strings survive). Any write runs in one transaction: on a mismatch it is
**rolled back** and the script exits non-zero.

## Running inside the `dietapp-server` container

The production deployment runs the image on the `nextcloud_nextcloud-net`
network and gets `DATABASE_URL` / `DB_SCHEMA` from `.env` (compose `env_file`).
The migration script is not baked into the image, so mount it (and the SQLite
file) into the running container and execute with `PYTHONPATH=/srv` so the
server's `app` package resolves. The container's own environment already
carries `DATABASE_URL`.

```bash
# Copy the script and the legacy database into the running container.
docker cp scripts/migrate_legacy_sqlite.py dietapp-server:/tmp/migrate_legacy_sqlite.py
docker cp ~/diet.db dietapp-server:/tmp/diet.db

# 1) Dry run.
docker exec -e PYTHONPATH=/srv dietapp-server \
  python /tmp/migrate_legacy_sqlite.py --sqlite /tmp/diet.db --username digit1024 --dry-run

# 2) Real run (add --force only to replace that user's existing meals).
docker exec -e PYTHONPATH=/srv dietapp-server \
  python /tmp/migrate_legacy_sqlite.py --sqlite /tmp/diet.db --username digit1024
```

If the container cannot reach the target database through its environment,
pass `--database-url` explicitly (and `--schema` if it differs from `DB_SCHEMA`).
The script applies pending migrations to head itself, so it works against a
freshly created database.
