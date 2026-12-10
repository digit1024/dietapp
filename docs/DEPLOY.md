# DEPLOY — Postgres topology, migrations, and operations

Companion to [STACK.md](STACK.md) (conventions) — this file is about running
the Diet Tracker server against PostgreSQL 17. Two supported topologies, one
code path: the server only ever reads `DATABASE_URL` / `DB_SCHEMA` and migrates
itself to head at startup.

> **Phase status (B3).** Multi-user auth, per-request tenant isolation, the
> accounts-only admin surface (`/api/v1/admin/*`), the `admin_audit_log`, a
> self-service password change, flag-gated self-registration, and the
> server-owned user settings (`GET/PUT /api/v1/me/settings` — goals +
> validated preferences; the Flutter client syncs them and caches them for
> offline use) are **implemented**. Recipes +
> private-recipe quota (B4, `max_private_recipes` is settable but not yet
> enforced), the admin *panel* (B5 — the JSON API exists, no UI), and the food
> translation pipeline (B6) are **upcoming**. Self-registration is scaffolded
> but **disabled by default** (`REGISTRATION_ENABLED=false`) and its captcha /
> email-confirmation steps are stubs — see [REGISTRATION.md](REGISTRATION.md).
> Nothing below documents unimplemented behaviour.

---

## 1. Topology A — bundled `db` service (fresh install / dev / CI)

```bash
python3 scripts/gen_env.py        # writes .env with strong random secrets
scripts/build_app.sh              # optional: serve the Flutter web bundle at /
docker compose up -d --build
curl -sf http://localhost:8000/healthz
```

What happens:

- `db` (`postgres:17-alpine`) initialises with `POSTGRES_USER/PASSWORD/DB`
  from `.env` into the named volume `pgdata`, and is published on
  **127.0.0.1:`POSTGRES_PORT` (default 5433)** — loopback-only and off the
  default port so it coexists with any other Postgres on the host.
- `server` waits for `db` to be `service_healthy` (`pg_isready`), receives a
  `DATABASE_URL` built from the `POSTGRES_*` values (host `db` inside the
  compose network), runs Alembic migrations in its lifespan, seeds the admin
  user, and opens the connection pool.
- The bundled `db` user owns the database, so migrations can `CREATE SCHEMA`
  and `CREATE EXTENSION` themselves — no DBA step needed.

Host-side tooling (pytest, bare uvicorn, `psql` via `docker exec`) reaches the
same database through the loopback port:

```bash
export DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp
cd server && python -m pytest -q        # uses <dbname>_test, created automatically
```

## 2. Topology B — external Postgres (the shared production instance)

Production points at the owner's existing Postgres, which hosts another
project. Set in `.env`:

```bash
DATABASE_URL=postgresql://dietapp:<password>@your-db-host:5432/dietapp
DB_SCHEMA=dietapp          # the app's private namespace — pick a unique one
```

and start the server without the bundled db:

```bash
docker compose up -d --no-deps server
```

(Or deploy the `dietapp-server` image however you like — it has no dependency
on compose; it only needs the environment.)

### Role privileges (one-time, ask the DBA)

The app role needs, on the target database:

- `CONNECT`, and `CREATE` on the database (to create its own schema) — or have
  the DBA pre-create the schema and grant `CREATE, USAGE ON SCHEMA <schema>`.
- **Extensions:** food search requires `pg_trgm` and `unaccent`. The startup
  migration tries `CREATE EXTENSION IF NOT EXISTS … SCHEMA <schema>` itself.
  On a locked-down shared instance that needs elevated privileges; the
  migration then **fails loudly** with this instruction rather than limping on
  to a confusing runtime error. The DBA runs, once:

  ```sql
  CREATE EXTENSION IF NOT EXISTS pg_trgm;
  CREATE EXTENSION IF NOT EXISTS unaccent;
  ```

  (Installing into `public` is fine: the runtime `search_path` is
  `<schema>, public`, and already-installed extensions are detected and reused
  wherever they live.)

### Isolation guarantees

- Every object the app creates — tables, indexes, the `fold()` function,
  `alembic_version` — lives in `DB_SCHEMA`. Nothing is ever created in
  `public`; the other project's objects are never read or written.
- `DB_SCHEMA` must be a plain SQL identifier (`[A-Za-z_][A-Za-z0-9_]*`);
  startup refuses anything else.
- Per-connection `statement_timeout` (`DB_STATEMENT_TIMEOUT_MS`, default
  30 s) stops a runaway query from hogging the shared server. Pool size is
  `DB_POOL_MIN_SIZE`..`DB_POOL_MAX_SIZE` (default 2..10) — keep `max_size`
  modest on a shared instance.

## 3. Migrations

- Applied **at app startup**, in the lifespan (`app.db.run_migrations`):
  one code path for compose, bare uvicorn, scripts, and tests. Idempotent —
  a revision fast-path skips Alembic when already at head, and a
  `pg_advisory_lock` serialises overlapping redeploys.
- Manual runs are equivalent:

  ```bash
  cd server && alembic upgrade head      # honours DATABASE_URL / DB_SCHEMA
  alembic current
  ```

- Schema changes ship as new hand-written SQL revisions under
  `server/alembic/versions/` (see STACK.md §6a). Never edit an applied
  revision.

## 4. Backups

Bundled topology — dump the whole database (schema + data):

```bash
docker exec dietapp-db pg_dump -U dietapp -Fc dietapp > dietapp-$(date +%F).dump
# restore:
docker exec -i dietapp-db pg_restore -U dietapp -d dietapp --clean --if-exists < dietapp-….dump
```

External/shared topology — dump **only the app schema** so the other project
is never touched:

```bash
pg_dump -h your-db-host -U dietapp -d dietapp -n dietapp -Fc > dietapp-schema-$(date +%F).dump
pg_restore -h your-db-host -U dietapp -d dietapp --clean --if-exists < dietapp-schema-….dump
```

Extensions live at database level: dump/restore them once per database (or let
the migration recreate them where privileges allow). The named volume `pgdata`
is the bundled db's storage; snapshots of it are a valid coarse backup only
with the container stopped.

## 5. Food data

```bash
# USDA Food Data Central JSON -> Postgres (idempotent, ON CONFLICT DO NOTHING)
python3 scripts/import_foods.py FoodData_Central_foundation_food_json.json
python3 scripts/import_foods.py fdc.json --language pl   # B6 translation prep

# One-time import of the legacy Sequelize diary (~/diet.db -> meals)
python3 scripts/migrate_diet_db.py --dry-run
python3 scripts/migrate_diet_db.py
```

Both scripts migrate the schema to head themselves and honour
`DATABASE_URL`/`--database-url`.

## 6. Managing user accounts

Two ways to administer accounts, sharing one code path (`app.users` +
`security.hash_password`): the admin HTTP API (`/api/v1/admin/*`, needs an
admin token) and `scripts/manage_users.py` (direct DB access, for bootstrapping
and operations without the API). Every account change writes an
`admin_audit_log` row.

### The bootstrap admin

Startup seeds exactly one admin from `ADMIN_USER` + (`ADMIN_PASSWORD_HASH` if
set, else `ADMIN_PASSWORD`), idempotently, so a fresh deployment has a working
admin. **This is a bootstrap only** — login authenticates against the `users`
table, not these env values. **Change the bootstrap password after first
login:**

```bash
# Self-service (knows the current password):
curl -X POST localhost:8000/api/v1/me/password -H "Authorization: Bearer $TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"current_password":"<ADMIN_PASSWORD>","new_password":"<new-strong-password>"}'
# Or operator reset (no current password needed), from the repo root:
python3 scripts/manage_users.py reset-password admin
```

Redeploying does **not** rotate the stored hash, so a changed password survives
restarts.

### The CLI

`scripts/manage_users.py` honours `DATABASE_URL`/`DB_SCHEMA` (or
`--database-url`/`--schema`), migrates to head first, and prompts for passwords
with hidden input (never accepts them as flags). `--help` lists everything:

```bash
python3 scripts/manage_users.py list
python3 scripts/manage_users.py create alice --email alice@example.com
python3 scripts/manage_users.py create bob --role admin
python3 scripts/manage_users.py approve penny            # pending -> active
python3 scripts/manage_users.py suspend sue --reason spam  # kills sue's live tokens
python3 scripts/manage_users.py reactivate sue
python3 scripts/manage_users.py set-role alice admin
python3 scripts/manage_users.py set-quota alice 25       # max_private_recipes override
python3 scripts/manage_users.py set-quota alice --default # clear the override
python3 scripts/manage_users.py reset-password alice
```

### Suspension and demotion are immediate

Authorisation never trusts a token's claims: every request re-loads the account
from the database (see STACK.md §5). Suspending a user or demoting an admin
takes effect on their **next request** — already-issued tokens stop working at
once, with no cache TTL or token revocation list to wait for.

## 7. Upgrading

```bash
git pull && docker compose up -d --build
```

The new container migrates to head on startup before serving; the advisory
lock makes a brief old/new overlap safe. Rollback of *code* is
`docker compose up -d --build` on the previous revision — note that Alembic
downgrades are **not** run automatically; `alembic downgrade` is a manual,
deliberate act.
