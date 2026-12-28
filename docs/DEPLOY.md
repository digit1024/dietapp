# DEPLOY — Postgres topology, migrations, and operations

Companion to [STACK.md](STACK.md) (conventions) — this file is about running
the Diet Tracker server against PostgreSQL 17. Two supported topologies, one
code path: the server only ever reads `DATABASE_URL` / `DB_SCHEMA` and migrates
itself to head at startup.

> **Phase status (B7).** Multi-user auth, per-request tenant isolation, the
> accounts-only admin surface (`/api/v1/admin/*`), the `admin_audit_log`, a
> self-service password change, flag-gated self-registration, the server-owned
> user settings (`GET/PUT /api/v1/me/settings` — goals + validated preferences;
> the Flutter client syncs them and caches them for offline use), the
> **recipes** domain (`GET/POST/PUT/DELETE /api/v1/recipes`, the
> `/admin/recipes` global library, the enforced private-recipe quota, and
> `POST /api/v1/recipes/{id}/log` to snapshot a recipe into the diary), and the
> client **recipe UI** plus the **admin panel** (B5) are **implemented**. The
> **food translation pipeline (B6)** and public **self-registration** remain
> **pending**. The legacy Node/React trees and their systemd /
> in-process-HTTPS deployment scripts were removed in B7; **Docker Compose is
> the deployment story** (topology A below). Self-registration is scaffolded
> but **disabled by default** (`REGISTRATION_ENABLED=false` is only the startup
> seed — an admin runtime override wins; §9) and its captcha
> step is a stub — see [REGISTRATION.md](REGISTRATION.md). Email confirmation and password
> reset need mail settings: [EMAIL.md](EMAIL.md).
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

The **recommended production shape is least-privilege**: the DBA pre-creates
the app schema and pre-installs the two extensions, and the app role then needs
*no* database-level `CREATE` at all.

```sql
-- as a DBA, on the target database, once:
CREATE SCHEMA dietapp AUTHORIZATION dietapp;      -- or owned by the DBA:
--   CREATE SCHEMA dietapp;
--   GRANT USAGE, CREATE ON SCHEMA dietapp TO dietapp;
CREATE EXTENSION IF NOT EXISTS pg_trgm;
CREATE EXTENSION IF NOT EXISTS unaccent;
GRANT CONNECT ON DATABASE dietapp TO dietapp;
```

Why each piece is needed:

- **The schema.** `alembic/env.py` checks `pg_namespace` and only runs
  `CREATE SCHEMA` when the schema is *absent*. That check matters:
  `CREATE SCHEMA IF NOT EXISTS` still demands `CREATE ON DATABASE` even when
  there is nothing to create, so a pre-provisioned schema is what lets the app
  start without that grant.
- **The extensions.** Food search needs `pg_trgm` and `unaccent`. In PG 17 both
  are *trusted*, so `CREATE EXTENSION` no longer needs a superuser — but it
  still needs `CREATE ON DATABASE`, which the locked-down shape above does not
  grant. Pre-installing them (into `public` is fine: the runtime `search_path`
  is `<schema>, public`, and already-installed extensions are detected and
  reused wherever they live) is therefore part of the DBA step.
- If you would rather let the app do both itself — the bundled-`db` topology
  works this way — grant it instead:

  ```sql
  GRANT CREATE ON DATABASE dietapp TO dietapp;
  ```

### What a privilege failure looks like

Startup **fails loudly and exits with code 2** (`app.db.EXIT_PRIVILEGES`) after
printing the exact SQL to run, the role to run it for, and the database to run
it on — for example:

```
Database privilege missing — the server cannot start.

Food search needs the Postgres extension "unaccent", and the
role "dietapp" may not install it into the database "dietapp". …

    CREATE EXTENSION IF NOT EXISTS unaccent;
```

There is no stack trace, no driver internals and no local file paths in that
output, and the server never limps on to a confusing runtime
`function unaccent(text) does not exist`. Both entry points behave the same:
the app lifespan (`docker logs dietapp-server`) and a manual
`cd server && alembic upgrade head`.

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

# One-time migration of a legacy diet.db for a named user account, including
# the global foods/ingredient reference (see docs/MIGRATION.md).
python3 scripts/migrate_legacy_sqlite.py --dry-run
python3 scripts/migrate_legacy_sqlite.py --username digit1024
```

Both scripts migrate the schema to head themselves and honour
`DATABASE_URL`/`--database-url`.

### 5a. OFF refresh pipeline (P5)

The Open Food Facts catalog is refreshed by ONE scheduled entry point —
`scripts/off/run_refresh.sh` (fetch → slice → normalize → merge-existing load
→ artifacts → scan-miss prune; flock-guarded, disk-preflighted, fail-fast per
stage). The full operator documentation lives in **`scripts/off/README.md`**
("Scheduler" + "OPERATOR RUNBOOK"): systemd timer/crontab samples, the weekly
cadence decision, the first-deploy sequence on a real instance (0006→0009
migration window ≈30–45 s of blocked food reads for the FDC transform —
plan a short maintenance window), and the rollback ladder. Production runs
target the APP database and must opt in explicitly:
`run_refresh.sh --db <POSTGRES_DB> --allow-app-db`.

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
once, with no cache TTL or token revocation list to wait for. The same is true
for Personal Access Tokens (`pat_…`): they resolve to their owner through the
same per-request DB reload, so revoking a token (or suspending its owner) kills
it on the very next call. Tokens are user-only; there is no admin route to see
or revoke another user's tokens.

## 7. Upgrading

```bash
git pull && docker compose up -d --build
```

The new container migrates to head on startup before serving; the advisory
lock makes a brief old/new overlap safe. Rollback of *code* is
`docker compose up -d --build` on the previous revision — note that Alembic
downgrades are **not** run automatically; `alembic downgrade` is a manual,
deliberate act.

## 8. Reverse proxy, TLS and forwarded headers

The container is published **directly** by default (`docker-compose.yml` maps
`SERVER_PORT` straight to uvicorn; there is no reverse proxy in that
topology). Because of that, `server/docker-entrypoint.sh` launches uvicorn
with **`--no-proxy-headers`**: `X-Forwarded-For` / `X-Forwarded-Proto` are
ignored and `scope["client"]` is the real socket peer.

This is a rate-limiting control, not a cosmetic one. `app/deps._client_ip`
keys every limiter on the socket peer and never on a request header — but
uvicorn's own defaults are `proxy_headers=True` with
`forwarded_allow_ips="127.0.0.1,::1"`, and its `ProxyHeadersMiddleware`
rewrites `scope["client"]` from `X-Forwarded-For` *before* the application
runs. On a directly published port that lets any caller rotate the header and
pick its own bucket: the per-IP login budget and the global budget both stop
working, and a password spray becomes unlimited. (The per-*username* failed
-login budget is keyed on the account, so it survives either way — it slows a
targeted brute force but cannot stop a spray across many usernames.)

### Putting a proxy in front

Set **both** of these in `.env` (they are read by the entrypoint, not by
`app.config.Settings`):

```bash
TRUST_PROXY_HEADERS=true
FORWARDED_ALLOW_IPS=<the proxy's address as this container sees it>
```

- Behind **nginx/traefik/caddy on the same host or docker network**, that is
  the proxy's address on the compose network (typically the gateway, e.g.
  `172.18.0.1`) or `127.0.0.1` for a host-network proxy. A comma-separated
  list or a CIDR is accepted; `*` trusts everyone and is never correct here.
- Behind **Cloudflare Tunnel** with `cloudflared` on the host and the server in
  Docker, the container sees the tunnel as the **gateway of its Docker network**
  (e.g. `172.18.0.1`), not as `127.0.0.1`. Cloudflare appends the visitor's
  address to `X-Forwarded-For` without any setting, so limits are per visitor.
  Publish the port on `127.0.0.1` only: other ways into it can also look like the
  gateway. Worked example: [PLAY_DEPLOY.md](PLAY_DEPLOY.md) §2.
- **TLS is the proxy's job.** uvicorn here serves plain HTTP; terminate TLS in
  the proxy and forward `X-Forwarded-Proto: https`. Do not add `--ssl-*` flags
  to the container.

The entrypoint **refuses to start** if `TRUST_PROXY_HEADERS=true` and
`FORWARDED_ALLOW_IPS` is empty (uvicorn would silently fall back to its spoofable
default) or trusts everyone (`*`, `0.0.0.0/0`: uvicorn would then believe the entry
the client wrote itself). Limits treat an IPv6 visitor's whole `/64` as one address.

### What happens if you get it wrong

| Mistake | Effect |
|---|---|
| Behind a proxy, left at the default (`TRUST_PROXY_HEADERS` unset) | No bypass — the safe direction. Every request shares the proxy's **one** rate-limit bucket, so a busy deployment throttles itself, and access logs record the proxy's address instead of the client's. |
| Exposed directly, `TRUST_PROXY_HEADERS=true` | **The bypass above.** Any client can defeat the per-IP and global rate limits. Never do this. |
| `FORWARDED_ALLOW_IPS` wider than the actual proxy (e.g. a whole `/8`, or `*`) | Anyone able to reach the port from inside that range can spoof the header. Name the proxy precisely. |
| Multiple proxy hops | List only the hop that connects directly to this container; uvicorn walks the `X-Forwarded-For` chain from the right, dropping one entry per trusted hop. |

---

## 9. API documentation and the published surface

By default the server serves the interactive API surface — `/docs` (Swagger UI),
`/redoc`, and the machine-readable `/openapi.json`. All three are
**unauthenticated**; set `DOCS_ENABLED=false` in `.env` to remove them on a
public deployment.

This is a deliberate trade, and it is safe because the spec is a *map*, not a
key:

- **Every path still enforces auth.** The published admin surface
  (`/api/v1/admin/*`) is accounts-only (list/create/approve/suspend/reactivate/
  role/quota/password, audit-log read, the `registration` on/off control) and
  every one of those endpoints requires a DB-verified admin token. There is no
  admin route that addresses another user's meals, food, or settings — the spec
  advertises capability, never data.
- **The paths are conventional anyway.** `/docs` and `/openapi.json` are the
  FastAPI defaults; hiding them obscures nothing an attacker would not guess
  from the `server/app/routers/` layout. They are not a secret.
- **Publishing the spec is load-bearing for the tenancy tests.**
  `tests/test_tenancy.py` pins the admin route allowlist by reading
  `/openapi.json` from *outside* the app, so an accidental new admin route
  fails a test rather than slipping through.

A **disabled feature is never published**: while the self-registration switch
resolves to false, `/api/v1/register` is absent from the schema *and*
indistinguishable from an unknown path (it does not exist in the router, so it
answers a 404/405 exactly like a typo — no `not_found` tell).

That switch is **persisted at runtime** (migration `0006_runtime_flags`), with
two layers:

- `REGISTRATION_ENABLED` is only the **startup default** — migration `0006`
  seeds `app_runtime_flags.registration_enabled` from it **once**, when the row
  is absent, and never overwrites an existing row. Changing the env variable and
  restarting a deployment whose override was already written therefore changes
  nothing.
- `POST /api/v1/admin/registration` (`{"enabled": bool}`, admin token) stores
  the override, which **wins across restarts**, and writes one
  `admin_audit_log` row per toggle (`registration.enable`/`registration.disable`,
  `target_user_id` NULL). `GET /api/v1/registration/status` is the public
  `{"enabled": bool}` read; it always exists and is the only disclosure of the
  state. Neither route needs a restart: the flipped value takes effect on the
  next request and the OpenAPI advertisement is regenerated.

**Single-process caveat.** The resolved value is cached in the process. The
supported v1 deployment is one uvicorn container, so this is exact. Do **not**
run multiple workers/replicas and expect a toggle to be seen by all of them:
each process would keep serving its own cached value until it restarted. A
multi-worker deployment needs a shared store (or an explicit invalidation
signal) before this switch is trustworthy — document and add that first.

If your threat model still disfavours publishing an inventory of endpoints, set
`DOCS_ENABLED=false`; nothing in the client or in CI depends on the live
endpoints (the test suite reads the in-process `app.openapi()` directly).

---

## 9a. Remote MCP server for Claude

Optional and off by default. Set `MCP_ENABLED=true` and `MCP_PUBLIC_URL` in
`.env`; setup, proxy requirements and rate-limit behaviour: [MCP.md](MCP.md).
Migration `0013` (new tables only) runs at startup either way. Turning MCP off
needs only `MCP_ENABLED=false` and a redeploy.

### Rolling back past `0013`

An image from before `0013` **does not start** against a migrated database
(`Can't locate revision identified by '0013'`). Downgrade first, using the NEW
image (the old one does not contain the script). This drops the MCP tables, so
every Claude connection has to sign in again and `request_id` history is lost;
meals are untouched.

```bash
docker exec dietapp-server alembic downgrade 0012   # new container still running
# then immediately deploy the old image; a restart of the new one upgrades again
```

With the home-lab compose file, if the previous image was tagged before the
upgrade (`docker tag dietapp-server:lab dietapp-server:pre-mcp`):

```bash
docker tag dietapp-server:pre-mcp dietapp-server:lab
local/deploy.sh --no-build --skip-web
```

If the new container cannot run, do the downgrade in a one-off container of the
new image with the same `DATABASE_URL` and network
(`docker run --rm --env-file … --network … <new-image> alembic downgrade 0012`).

---

## 10. First-run onboarding

`ONBOARDING_REQUIRED` (default `true`) controls the **client-side redirect**
that sends an account with `users.onboarding_completed_at IS NULL` to the
first-run setup flow. It is reported by `GET /api/v1/me/profile` as
`onboarding.required`; the server deliberately does **not** block other API
endpoints on it, so an operator can set `ONBOARDING_REQUIRED=false` and restart
to disable the gate if the flow misbehaves. Stored profiles, goals, and the
completion flag are untouched by the switch.

Migration `0005_onboarding` is one-shot: it grandfathers only the accounts that
existed when it ran (`onboarding_completed_at = migration time`,
`onboarding_version = 0`). Accounts created afterwards start at `NULL` / `0`;
re-running the migration does not re-backfill them.
