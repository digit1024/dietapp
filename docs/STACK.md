# STACK — shared convention contract

This document is the **single source of truth** for how Diet Tracker is built.
It is deliberately repo-agnostic: the same contract is followed by the sibling
reference project **Helio** (`zeveresp`), which is the blueprint Diet Tracker was
migrated onto. When the two disagree, Helio's *shape* wins and this file records
the dietapp-specific deviations.

Audience: humans and agents making changes to `server/`, `app/` (Flutter),
`scripts/`, or CI. Read it before writing code.

`CONTRIBUTING.md` still governs commit/PR etiquette and the agent workflow; where
it describes the retired legacy stacks (removed in B7), this file wins.

---

## 1. Repo layout

```
dietapp/
├── server/                  # FastAPI backend (Python 3.13) — the only backend
│   ├── app/
│   │   ├── __init__.py      # __version__ — single source of truth for the API version
│   │   ├── config.py        # pydantic-settings Settings + lru_cached get_settings()
│   │   ├── db.py            # psycopg3 async pool, run_migrations(), startup admin seeding
│   │   ├── security.py      # password hashing + JWT encode/decode (no HTTP knowledge)
│   │   ├── deps.py          # FastAPI dependencies: db_conn (async), current_user, require_admin, rate limits
│   │   ├── models.py        # pydantic request/response schemas
│   │   ├── aggregate.py    # pure business logic for the meals domain (async, per-user scoped)
│   │   ├── foods.py         # OFF-aware food reads: search / detail / barcode / scan-miss (async)
│   │   ├── portions.py      # canonical portions helpers (pure stdlib, shared by migration + scripts)
│   │   ├── off_rules.py     # shared OFF read-path rules: D4 market map, barcode validation, image CDN, display-order SQL fragments (pure stdlib)
│   │   ├── users.py         # pure business logic for accounts/auth/admin/audit (async)
│   │   ├── user_settings.py # pure business logic for goals/preferences (async, self-scoped)
│   │   ├── templates.py     # pure business logic for reusable meal templates (async, private + global; B4 "recipes", renamed P6a)
│   │   ├── runtime_flags.py # persisted admin overrides for process switches (registration_enabled)
│   │   ├── routers/         # thin HTTP: auth.py, meals.py, foods.py, settings.py, templates.py (+ deprecated /recipes alias mount), admin.py, errors.py
│   │   └── main.py          # create_app() factory, lifespan (migrate+pool), middleware, SPA
│   ├── alembic/             # migrations: async env.py + hand-written SQL versions/
│   ├── alembic.ini
│   ├── tests/               # pytest: conftest.py + test_*.py (run against Postgres)
│   ├── static/              # GENERATED — `flutter build web` output (gitignored)
│   ├── Dockerfile
│   ├── docker-entrypoint.sh  # launches uvicorn; owns the proxy-header trust boundary
│   ├── .dockerignore
│   └── requirements.txt
├── app/                     # Flutter client (web + Android, one codebase)
│   ├── lib/
│   │   ├── core/            # api/, auth/, config/, theme/ — infrastructure, no UI
│   │   ├── data/            # repositories — the only place HTTP is called
│   │   ├── domain/          # models — immutable, hand-written fromJson
│   │   ├── features/        # one dir per feature: screens + providers (+ widgets/)
│   │   └── widgets/         # shared cross-screen presentational components
│   ├── test/                # unit + widget tests
│   ├── integration_test/    # tagged `e2e`
│   └── pubspec.yaml
├── scripts/                 # operational helpers (build_app, food import, env generation, legacy migration, manage_users)
├── data/                    # legacy runtime artefacts (gitignored except .gitkeep)
├── docs/                    # STACK.md (this file), DEPLOY.md, REGISTRATION.md and friends
├── docker-compose.yml       # server + postgres:17 `db` service
├── .env.example             # documented template — never a real secret
├── ruff.toml  .editorconfig  .gitleaks.toml  LICENSE
└── CONTRIBUTING.md
```

The legacy `backend/` (Node/Express) and `frontend/` (React) trees were removed
in B7; they are not part of the repository.

---

## 2. Server layering (strict)

```
routers/*.py  →  aggregate.py / foods.py / users.py / user_settings.py / templates.py / profile.py  →  db.py
    ↓   ↓                     ↓          ↓                ↓
models.py deps.py         security.py  security.py     off_rules.py (pure)
               ↓
           config.py
```

The remote MCP server (off by default, [docs/MCP.md](MCP.md)) adds
`routers/oauth.py` → `oauth.py` (OAuth storage and policy, the SDK's provider
interface) / `mcp_tools.py` (tools over `aggregate` and `foods`) / `cimd.py`
(guarded client-metadata fetch). None of them imports FastAPI, and none is
imported while `MCP_ENABLED` is false. Its routes speak the OAuth and MCP wire
formats, not the §4 envelope.

`routers/errors.py` is a thin translation layer (users/recipes/tokens/profile-
domain error → the standard envelope); it is part of `routers/` and imports
only `users`, `recipes`, `tokens`, `profile` and `fastapi`.

| Layer | May import | Must not |
|---|---|---|
| `routers/` | `deps`, `models`, `config`, `users`, `aggregate`, `foods`, `user_settings`, `templates`, `profile`, `tokens`, `runtime_flags`, `off_rules`, `fastapi` | Contain SQL. Contain business rules. (P6a history fusion COMPOSES sections from `aggregate`/`templates` calls in the search handler — the ranking rules themselves all live in the domains.) |
| `aggregate.py`, `foods.py` | `db`, `config`, `off_rules`, `user_settings` (default-constants only), stdlib | Import `fastapi`. Know about `Request`/`Response`. |
| `aggregate.py` additionally (P6a) | owns the meal_items write/read paths, the dual-read summary aggregate and the history-fusion ranking queries | Trust client macros for catalog items. Let a meal exist without items. |
| `templates.py` (was `recipes.py`) | `aggregate` (shared `iso`/pagination/SUM_CAP helpers + the v2 item primitives the composite log path writes), `off_rules` (display-order fragment), `psycopg` (FK error translation), stdlib | Import `fastapi`. Know about `Request`/`Response`. Return an owner id (the shared/private split is expressed as `is_global`). |
| `off_rules.py`, `portions.py` | stdlib only | Import `fastapi`, `db`, or any other app module. They are the shared pure-rule layer — D4 language→market map, barcode/junk validation, OFF image-CDN derivation, portions canonicalisation, display-preference SQL fragments. `config.py` may defer-import only `off_rules` (the market-map merge), the same exception class as `__version__`. The scripts/off pipeline and migration 0007 keep textual copies pinned equal by `tests/test_off_rules.py` / `tests/test_off_normalize.py`. |
| `runtime_flags.py` | `config`, `users` (`record_audit` only), `psycopg`, stdlib | Import `fastapi`. Know about `Request`/`Response`. Select or write user content. |
| `users.py` | `security`, `aggregate` (shared `iso`/pagination helpers only), `db`, `config`, `psycopg` (error translation), stdlib | Import `fastapi`. Know about `Request`/`Response`. Import `routers`. Select from `user_settings` (the admin-never-sees-user-data invariant). |
| `tokens.py` | `security`, `users` (per-request auth reload only), `aggregate` (shared `iso`/pagination helpers only), stdlib | Import `fastapi`. Trust a token's own role/status (a PAT carries none). Select anything but `personal_access_tokens`/`users`. |
| `user_settings.py` | `aggregate` (shared `iso` helper only), `psycopg` (JSONB adapter), stdlib | Import `fastapi`. Be imported by `users.py` or `routers/admin.py`. Address any row but the caller's own. |
| `profile.py` | `plan` (pure calculation), `user_settings` (goal columns/provenance), `users` (`setup_status` re-export only), `aggregate` (shared `iso` helper only), stdlib | Import `fastapi`. Address any row but the caller's own profile/settings. Read another user's profile from an admin route. |
| `db.py` | `config`, `security` (startup seeding only), `psycopg`/`psycopg_pool`/`alembic`, stdlib | Contain business rules. |
| `security.py` | stdlib, `jwt` | Import `fastapi` or `db`. |
| `deps.py` | `config`, `db`, `security`, `users`, `tokens`, `fastapi` | Contain business rules (the per-request account load is delegated to `users.load_for_auth`; PAT resolution to `tokens.authenticate_pat`). |
| `models.py` | `pydantic`, stdlib `re`/`typing` | Import `fastapi`, `db`, or business modules. |
| `config.py` | `pydantic_settings` | Import anything from the app except a deferred `__version__` and a deferred `off_rules` (pure stdlib — the LANG_MARKET default). |

`deps.py` is allowed to import `users` because per-request authorisation
*is* an infrastructure concern, but it must not re-implement it: the actual
account load and status/role decision live in `users.load_for_auth`.
`users.py` importing the shared temporal/pagination helpers from `aggregate`
is a one-way dependency (aggregate never imports users), so there is no cycle.

`alembic/env.py` and the version scripts sit outside this table (they are
migration tooling, not request-path code) and import `app.config` plus
`app.db` — the latter for the worded-failure pair `MigrationPrivilegeError` /
`MigrationDataError` and their exit codes `EXIT_PRIVILEGES` / `EXIT_DATA`, so
a missing database privilege or data a migration refuses to rewrite is
reported the same way whichever entry point ran the migration. `app.db`
imports alembic lazily *inside* `run_migrations()`, so there is still no
import cycle.

Business functions are **pure-ish**: they take `(conn, settings, now=None, ...)`
and return plain `dict`/`list`/scalars (temporal values serialised to their
wire strings inside the business layer — no `datetime` objects escape). They
never raise `HTTPException`; routers translate a `None`/empty result into the
right status code. The `now=None` parameter exists so tests can pin time.

Routers are thin: read/validate input via pydantic, call **one** business
function, return its value. In dietapp, handlers are **`async def`** and await
every query — the psycopg3 pool is async, so no request work ever touches a
threadpool worker. (In Helio, handlers are sync `def` on the threadpool, which
is the right model for blocking sqlite3 — see §6.)

No ORM in either profile. dietapp: raw SQL through **psycopg 3** with bound
`%s` parameters everywhere; SQLAlchemy appears *only* inside the Alembic env,
never in application queries. Helio: stdlib `sqlite3` with bound parameters.

OpenAPI docs come from FastAPI itself (`/docs`, `/openapi.json`). Do not add
swagger-jsdoc, drf-spectacular, or any hand-written spec dependency.

---

## 3. Flutter layering (strict)

```
features/<x>/*_screen.dart   ← UI only
        ↓ watches
features/<x>/*_provider.dart ← Riverpod Notifier / FutureProvider
        ↓ calls
data/repositories/*_repository.dart
        ↓ calls
core/api/api_client.dart     ← the ONLY place Dio is constructed/used
```

Rules:

- **Widgets never call Dio.** Repositories never import Flutter widgets.
- `domain/models/` holds immutable classes with **hand-written `fromJson`**
  (see §4). No code generation, no `json_serializable`, no `freezed`.
- `core/` is infrastructure: `core/api/`, `core/auth/` (session token in
  `shared_preferences` — plain app preferences on native, web `localStorage`;
  **not** an OS keystore, because `flutter_secure_storage` has no real web
  implementation), `core/config/` (env + `--dart-define`), `core/theme/`.
- **Shared presentational components** used by two or more features live in
  `lib/widgets/`. Components used by exactly one feature live in
  `lib/features/<x>/widgets/`. Do not promote a widget to `lib/widgets/` until a
  second caller exists; do not duplicate one that already is there.
- One codebase, two targets: `flutter build web` (served by `server/static/`) and
  `flutter build apk`. No web-only or Android-only forks of business logic.
- **`shared_preferences` is a read-through cache for server-owned state, never
  the source of truth** (settings — goals + preferences, incl. `theme_mode` —
  since B3): the cache seeds the first frame (no theme flash, instant values),
  every successful server read/write refreshes it, and a connectivity failure
  falls back to the cached values with a non-blocking offline indication. A
  failed SAVE surfaces an error and keeps the previous values — it never
  pretends it succeeded. The LOOK is the exception (`appearanceProvider`): it
  applies at once, stays on the device when the server cannot store it (offline,
  or too old for the key), is sent again later, and survives signing out so that
  the login screen has it.
- **Release builds are HTTPS only.** `core/config/server_url_policy.dart` is the
  single rule: native release builds accept only `https://` origins, debug and
  profile builds and web are unaffected. `buildDio` checks every request, the
  server dialog refuses the URL with a message, and a session stored for an
  `http://` server is dropped at startup with a notice on the login screen. The
  manifests say the same (`usesCleartextTraffic` is false in main, true in debug
  and profile), but Dart sockets do not honour that flag. Tests switch the rule
  on with `debugHttpsOnlyOverride`.
- **Android identity.** `applicationId` is `io.github.digit1024.dietapp` and can
  never change after the first Play upload; the Kotlin package and `namespace`
  keep the old name. `AppConfig.androidApplicationId` mirrors it (a test compares
  them). Release signing reads the gitignored `android/key.properties`.
- **Changing the server ends the session.** `AuthNotifier.setBaseUrl` drops the
  token before a different server's URL is stored or visible, so a token never
  reaches a server that did not issue it. Screens call `changeServer`, which also
  clears every cached value of the old server. `isSameServer` decides.
- **No device backup.** `allowBackup="false"` plus `res/xml/data_extraction_rules.xml`
  (Android 12+ ignores the flag for device transfer) keep the token and cached
  goals out of cloud backups and transfers.
- **Deleting an account** (`features/account/`) calls `POST /me/delete`, then
  signs out and removes that account's caches, drafts and remembered username. A
  new per-account `shared_preferences` key must be added to
  `clearLocalAccountData`.
- `flutter analyze` must be clean; prefer fixing the warning over `// ignore:`.

---

## 4. API contracts

### Success

**Bare domain objects.** No envelope.

```http
GET /api/v1/meals/3
200 → {"id":3,"date":"2026-12-09","time":"12:30","meal_name":"…","calories":400,…}

GET /api/v1/meals?date=2026-12-09
200 → {"total":2,"items":[…],"pagination":{"page":1,"limit":20,"total":2,
                                            "total_pages":1,"has_next":false,"has_prev":false}}
```

Collection endpoints always return `{"total": int, "items": [...]}` (plus
`pagination` when paged). `DELETE` returns `204` with an empty body.

### Failure

One envelope, everywhere, including `RequestValidationError` (422):

```json
{"error": {"code": "not_found", "message": "Meal not found", "details": {}}}
```

- `code` is a stable `snake_case` machine token (`unauthorized`, `not_found`,
  `validation_error`, `rate_limited`, or the HTTP status as a string when nothing
  better applies).
- `message` is safe to show a human. Never leak stack traces, SQL, or secrets.
- `details` carries per-field validation info when useful; `{}` otherwise.
- The legacy `{"success": true, "data": …}` / `{"success": false, "error": …}`
  shape is **gone**. Do not reintroduce it.

### Health

```http
GET /healthz  →  200 {"ok": true, "version": "1.0.0"}
```

Unauthenticated, mounted **outside** `/api/v1`, `Cache-Control: no-store`.
There is no `/health` and no `/api-docs*`.

### Health-data consent and age

`GET /me/profile` carries `health_consent: {granted, version, granted_at,
current_version}`. `POST /me/health-consent {version}` records consent to the current
text (409 `consent_version_mismatch` for any other), `DELETE` withdraws it (204): the
health profile and derived targets go, meals stay, and the account keeps the completed
"legacy" state. `profile.HEALTH_CONSENT_VERSION` and the app's `healthConsentVersion`
move together; raising them asks everybody again. Preview, completion and update need
the consent (403 `health_consent_required`), so an older app shows a readable message.
`POST /me/onboarding/skip` finishes setup without a profile. The age rule
(`profile.MIN_AGE`, 18) applies to writes only.

### Public pages

`GET /privacy` and `GET /delete-account` (`routers/legal.py`) serve the
self-contained HTML in `server/app/legal/`, the only copy. No login, not in the
OpenAPI schema, independent of the web bundle, and registered before the SPA
catch-all. Google Play links to these URLs: do not move them. The text describes
the public server, so anyone hosting their own should edit it.

### Meals — composite logging (P6a wire v2 + compat matrix)

A meal is a **header + ordered items** (`meal_items`, migration 0011). The
v2 shape is the source of truth; the flat columns are DEPRECATED MIRRORS that
every write path keeps current for the installed pre-P6 clients.

```http
POST   /api/v1/meals                 v1 flat body  → 201 (compat shim, §matrix)
POST   /api/v1/meals                 v2 body:
  {date, time?, name?, notes?, items:[{food_id?, label?, grams, unit?,
   calories?, protein?, carbs?, fat?, fiber?, sugar?}]}                 → 201
GET    /api/v1/meals[?date=&page=&after=]   rows + items[] (additive)
GET    /api/v1/meals/{id}                    row + items[] + totals
PATCH  /api/v1/meals/{id}              v2: header merge + FULL items[] replace
PUT    /api/v1/meals/{id}              v1 flat merge (installed clients; §matrix)
POST   /api/v1/meals/{id}/relog        {date?} → 201 (server-side copy)
DELETE /api/v1/meals/{id}              → 204
GET    /api/v1/meals/summary/{date} · /summary/weekly   SAME shape as v1
```

- **Item contract.** `grams` (0, 5000] (bound shared by models / domain /
  the 0011 CHECK — equality pinned, LIVE constraint text included, by
  `tests/test_meals_v2.py::test_v2_bounds_pinned_equal_across_layers`),
  `label` NOT NULL (displayed name snapshot), 1..50 items per meal — **zero
  items is impossible** (a meal without lines is a 422, the expressed pre-P6
  NOT NULL semantics). `macro_snapshot` is ALWAYS per-100 `unit`s + meta
  `{source: food|manual|legacy, origin: catalog|manual|legacy,
  food_source_id, image_base}`; line contribution is
  `snapshot.macro × grams / 100`.
  **Unit vocabulary (review B2):** a CATALOG item (`food_id` set) must carry
  `unit ∈ {g, ml}` (default `g`; anything else is a 422 worded on the `unit`
  field) — the food row's macros ARE per 100 g/ml and nothing else. A
  FREE-TEXT item defines its own unit (any ≤40-char text: `szt.`, `cup`…):
  its snapshot is per 100 of THAT unit by contract, so "per-100" stays
  truthful for every row the API can write. Legacy/backfilled lines
  (`food_id NULL`) keep their arbitrary unit through ALL reads — the gate is
  write-side only (pinned: unit survives GET and re-log). §6a's snapshot
  wording mirrors this.
- **Snapshot-not-trusted.** A `food_id` item's macros and label are
  RE-READ from the catalog at write time (`foods` row + the caller's
  display-language text); anything the client sends for them is IGNORED.
  Free-text items (no `food_id`) REQUIRE `label` + per-100 `calories`
  (other macros optional) and are flagged `origin='manual'`.
- **Totals & mirrors.** `totals` = unrounded per-line sum rounded ONCE
  (2 dp) — the exact old aggregate semantics, now over items. Every write
  mirrors: `meal_name` = `name` (default: first item label), macros =
  `round(totals,2)`; `quantity`/`unit` mirror the SINGLE item, NULL on
  composite headers (columns are nullable since 0011). `meal_type` stays
  DERIVED from `time`; v2 `time` omitted = server now (re-log re-derives).
- **History is frozen.** Snapshots are never re-read on reads; a catalog
  correction changes future logs only (pinned: header-edit-after-food-edit).
  `food_id` is `ON DELETE SET NULL` — deleting a product keeps its logged
  lines readable via `label` + snapshot with byte-stable totals.
- **relog.** Copies items VERBATIM (snapshots carried) under a fresh header
  (`date` default today, time = now → type re-derives); per-day `notes` are
  NOT copied. One round trip; tenancy 404-not-403.
- **Dual read (frozen rule).** Summary aggregates use ITEMS contributions
  when a meal HAS items and fall back to the flat columns for item-less rows
  (hand-seeded legacy rows; production is fully backfilled by 0011, whose
  `snapshot = flat × 100 / quantity` is the exact inverse of the line math —
  the 2026-12-19 production-clone replay confirmed byte-identical per-day
  2-dp totals for all 29 live (user,date) days × 6 macros).

- **P7c quick-log conventions (client).** The Today slot panel logs with the
  SAME v2 POST — `{date, time, items:[one line]}`, NO `name`/`notes` (the
  server's first-item-label default names the row). Time rule: the slot's
  canonical `defaultTimeForType` unless the slot IS the live band, then the
  real clock (logging breakfast at 11:00 must still land under Breakfast).
  Undo of a quick-log or a meal-✕ delete RE-POSTS the captured body
  (`bodyFromMeal` round-trips catalog + free-text lines verbatim, arbitrary
  units included — the per-100-of-unit contract makes the sztuka legacy rows
  byte-safe). Removing ONE line = PATCH with the remainder; the last line is
  a DELETE (zero items is a 422 by contract, so the client never sends it).

**Compat matrix (v2 wire vs the installed APK).** Removal of the v1 surface
happens in a FOLLOW-UP migration + route cut after P6c ships and one release
has passed; until then:

| surface | P6a behaviour | removal |
|---|---|---|
| POST /meals v1 flat body | shim: header + 1 item (mirrors = exact client values) | end of compat release |
| PUT /meals/{id} flat | merge mirrors verbatim + RESYNC items to that single record; on a multi-item meal this COLLAPSES the decomposition (quantity/unit fall back to the item sum / uniform unit, else `g`). **v1-client sentinels accepted (review N1):** the installed client re-sends its row MODEL (`meal.dart` fromJson defaults `quantity=0`, `unit=""` on composite rows); both read as "omit → recompute the mirrors from the items", so mixed-version edits work instead of dead-ending in a 422 (pinned against the exact `toUpdateJson` shape). Negative quantities / whitespace units stay 422. **P6b note:** even though the sentinels keep the old PUT usable on composite rows, the new edit sheet must prefer `PATCH … items[]` there (a PUT still collapses the decomposition; P6b ships first, this shim only covers APKs installed before it) | end of compat release |
| v1 keys on every meal response (`meal_name/quantity/unit/calories/protein/carbs/fat/fiber/sugar`) | always present; stored values, never re-derived from items (golden fixtures generated from the pre-p6 code pin byte-parity) | together with the columns |
| `name`, `items[]`, `totals` | ADDITIVE on every meal row/list/summary | permanent (v2) |
| summary/weekly envelope | unchanged keys and rounding (`meal_count` counts HEADERS) | permanent |
| POST /templates/{id}/log (and /recipes alias) | response keeps `quantity = servings, unit = "serving"` + totals mirrors; the meal now ALSO carries per-ingredient items (per-serving share, frozen snapshots). Totals are the unrounded line sums; pre-P6a stored the double-rounded per-serving×count snapshot — the two differ by **up to 0.005 × servings per macro (≤ 5 units at the 1 000-serving cap)**, the new side being the plan's frozen rounding | permanent |
| deprecated `meals` flat COLUMNS | kept NOT NULL except `quantity`/`unit` (0011 made them nullable); mirrors, never read when items exist | `0013`-style migration after the compat window (post-P6c): drop columns, flip dual read to items-only |

### Settings — the user's own goals + preferences (B3)

```http
GET /api/v1/me/settings   (bearer required)
200 → {"goals": {"calorie_goal": 2000, "protein_goal": 150, "carbs_goal": 200,
                 "fat_goal": 65, "fiber_goal": 28, "sugar_goal": 50},
       "preferences": {"language": "en", "theme_mode": "system",
                       "units": "metric", "week_start_day": 1,
                       "color_theme": "garden", "pure_black": false},
       "updated_at": "2026-12-10T09:00:00"}

PUT /api/v1/me/settings   (bearer required)
body: {"goals": {…}, "preferences": {…}}   ← both sections optional
200 → the full settings object after the update (same shape as GET)
```

- **Own-surface only.** Settings exist exclusively under `/me/...`. There is
  NO route — admin included — that addresses another user's settings, so
  cross-tenant access is unaddressable rather than merely denied (probes
  answer 404; the admin route allowlist test stays exactly as pinned in B2).
- **Merge contract for PUT** (also the handler's OpenAPI description):
  an omitted *section* is untouched — sending only `goals` never wipes
  `preferences` and vice versa. Within `goals`, fields merge individually
  (sent fields replace, omitted fields stay). Within `preferences`, the patch
  is shallow-merged into the stored JSONB via Postgres `jsonb || jsonb`
  (sent keys replace, unsent keys survive; keys cannot be removed, only
  overwritten). A body with neither section changes nothing and does not
  bump `updated_at`. "Leave unchanged" is **omission** — an explicit `null`
  is a 422.
- **Validation.** Goals are bounded (calories 500–10 000 kcal; protein/carbs/
  fat 0–1 000 g; fiber 0–200 g; sugar 0–500 g — storage sanity, not diet
  advice; rationale in `models.GoalsIn`). Preferences are a **closed
  allowlist**: keys `language` (`en`|`pl`), `theme_mode` (`light`|`dark`|
  `system`), `color_theme` (13 names, docs/BRAND_AND_GRAPHIC_GUIDELINES.md §3.1),
  `pure_black` (boolean), `units` (`metric`|`imperial`), `week_start_day` (ISO 1–7,
  Monday=1). Unknown keys and bad enum values are **rejected** with the
  standard 422 envelope — never silently dropped, never stored. The
  vocabulary lives in BOTH `models.PreferencesIn` and
  `user_settings.PREFERENCE_ENUMS`/`_INT_RANGES`/`_BOOLS`, pinned equal by a
  test; adding a key is a one-commit change in both files, never a migration.
- **Canonical defaults live on the SERVER** (`user_settings.DEFAULT_GOALS` /
  `DEFAULT_PREFERENCES`): 2000 kcal / 150 P / 200 C / 65 F (matching the
  client's historical device-local defaults), fiber 28 g / sugar 50 g (FDA
  daily values). NULL goal columns read back as defaults; a missing row is
  lazily re-created (never a 500). The Flutter client keeps defaults only as
  an offline/first-frame fallback.

### Personal Access Tokens — the user's own credentials (B8a)

```http
GET  /api/v1/me/tokens?page=1&limit=50  (JWT or PAT) → {"total": n, "items": [PatOut, …], "pagination": {…}}
POST /api/v1/me/tokens              (JWT or PAT) → 201 PatCreatedOut (token shown ONCE)
DELETE /api/v1/me/tokens/{id}       (JWT or PAT) → 204
POST /api/v1/me/tokens/revoke-all   (JWT or PAT) → {"revoked": <n>}
```

- **Own surface only.** Tokens live exclusively under `/me/tokens`; there is
  NO admin token route, so an admin can never list or revoke another user's
  credentials. Foreign/nonexistent ids answer **404**, never 403.
- **`PatOut`** = `{id, name, token_prefix, scopes, created_at, last_used_at,
  expires_at, revoked_at, active}`. `token_prefix` is a display-only leading
  slice of the token; `scopes` is a JSON array (v1 always `["*"]`); `active`
  is derived from `revoked_at IS NULL AND (expires_at IS NULL OR
  expires_at > now())` — v1 never sets `expires_at`, so it tracks revocation
  in practice, but the expiry clause is forward-compatible. The hash and
  plaintext never appear in a list. Tokens are listed with **`total` +
  `pagination`** because revoked
  rows are retained for history: the active-token cap bounds only *active*
  rows, so it cannot bound the list. `page`/`limit` default to 1/50 (max 100)
  and the list stays newest-first. Revoked tokens are **not** dropped — the UI
  shows them with `active:false`.
- **`POST /me/tokens`** body `{name, current_password}`. The current password
  is REQUIRED (re-auth) so a hijacked session cannot create a persistent
  credential; a wrong one is **403 `bad_current_password`** and creates
  nothing. The response is the `PatOut` fields PLUS the one-time plaintext
  `token` (`pat_…`). Minting is throttled per user (`PAT_CREATE_RATE_MAX`
  over `RATE_LIMIT_WINDOW_SECONDS`) and the active-token cap is a **409
  `token_limit_exceeded`** with `details.limit`.
- **Never expires** in v1 (`expires_at` is reserved and stays NULL); full user
  access (`scopes = '["*"]'`, not yet configurable).
- **Revocation is immediate** (next request → 401). `revoke-all` returns the
  count of tokens it actually revoked. Revoking an already-revoked token is
  idempotent (still 204).

### Templates — reusable meal containers (B4 "recipes", renamed by P6a)

> **Rename contract (P6a).** The tables moved `recipes`→`templates` /
> `recipe_ingredients`→`template_items` (migration 0012, pure RENAME — FKs,
> CHECKs and their confdeltype survive, re-pinned by
> `tests/test_migration_p6a.py` + `tests/test_schema.py`). The live routes are
> `/api/v1/templates` and `/api/v1/admin/templates`. The retired `/recipes`
> paths are **aliased onto the same handlers for exactly one release**
> (`Deprecation: true` + `Link: </api/v1/templates>; rel="deprecation"` on
> every method, 204s included — the alias router copies the ORIGINAL
> route-level dependencies, so the admin gate cannot be bypassed; a
> `test_tenancy` probe proves it). Payloads are byte-identical by
> construction (one route table, mounted twice). The word "recipe" survives
> ONLY in: the alias paths, the audit-history rows written before P6a
> (`recipe.create/update/delete` stay in `admin_audit_log` — history is
> immutable; new writes are `template.*` with `template_id=` details), and
> the `users.max_private_recipes` column + admin wire field (quota semantics
> unchanged, now covering both quotas). The UI word is **My Meals** (P6b).

Two kinds share one table, distinguished by `templates.owner_id`:

- `owner_id` NOT NULL → a user's **private** template (created via
  `/templates`).
- `owner_id` NULL → a **global/shared** template maintained by an admin via
  `/admin/templates` and readable by every authenticated user.

Macros are **computed, never stored**: for each ingredient
`macro * grams / 100` (foods macros are per 100 g; NULL counts as 0), summed
into an **unrounded raw total**. `totals = round(raw_total, 2)` and
`per_serving = round(raw_total / servings, 2)` — note that `per_serving` is
NOT `round(raw_total) / servings`; the two differ observably (raw 125.2215 / 4
is 31.31, not 31.3) and that choice is pinned by a test. Calories are kcal;
protein/carbs/fat are grams. Ingredient ordering is the request list order
(`position`).

```http
GET /api/v1/templates?scope=&q=    (bearer)  → page of visible templates
POST /api/v1/templates             (bearer)  → 201 private template (quota)
GET /api/v1/templates/{id}         (bearer)  → own private or global (else 404)
PUT /api/v1/templates/{id}         (bearer)  → own private only (else 404)
DELETE /api/v1/templates/{id}      (bearer)  → own private only (else 404) → 204
POST /api/v1/templates/{id}/log    (bearer)  → 201 composite diary meal (else 404)

GET /api/v1/admin/templates        (admin)   → global library only
POST /api/v1/admin/templates       (admin)   → 201 global template
PUT /api/v1/admin/templates/{id}   (admin)   → global only (private id → 404)
DELETE /api/v1/admin/templates/{id}(admin)   → global only (private id → 404) → 204

# one release only (Deprecation + Link headers, same handlers, same payloads):
/recipes … and /admin/recipes … mirror every route above
```

- **List filters.** `GET /templates` accepts optional `scope` ∈ {`all` (default),
  `private`, `global`} and `q` (case- and accent-insensitive name substring via
  the same `fold()` used by food search). `private` is the caller's own only,
  `global` is the shared library only, `all` is own private + global. Neither
  param can widen visibility past that set. Pagination/totals reflect the
  filtered set. Recipe names are not trigram-indexed, so `q` is a sequential
  scan — correct at current scale, deliberately not hidden.
- **Wire shape** (frozen from B4 — keys unchanged by the rename; bare object;
  list wraps `{"total","items","pagination"}`):
  `{id, name, description, servings, is_global, ingredients:[{id, food_id,
  food_description, grams, position, per_100g:{calories,protein,carbs,fat},
  macros:{…}}], totals:{…}, per_serving:{…}, created_at, updated_at}`. Each
  ingredient carries the food's `per_100g` macros and its own `macros`
  contribution, so a client edit screen needs no per-ingredient `/foods/{id}`
  call. The per-line contribution is computed from the unrounded food macros;
  summing it matches `totals` up to per-line 2-dp rounding. The owner is never
  exposed — a global recipe has none, and a private recipe is only ever visible
  to its owner.
- **Validation** (422): 1–100 ingredients; `food_id` must exist (`invalid_food`,
  details list the unknown ids) and be a positive int; `grams` finite, > 0,
  ≤ 100 000; `servings` finite, > 0, ≤ 1 000; `name` non-empty ≤ 200;
  `description` ≤ 2 000; no text field may contain a NUL byte (Postgres `text`
  cannot store one; it is rejected at the boundary, never a 500). `PUT` is
  partial: omitted fields stay, sent `ingredients` replace the list,
  `description` may be explicitly nulled.
- **Log to diary (composite since P6a).** `POST /templates/{id}/log` with
  `{date, time, servings}` (`date`/`time` validated like meal creation;
  `servings` finite, > 0, ≤ 1 000) resolves the template under the same
  visibility rule (own private or global, else **404**) and creates ONE
  composite diary meal for the caller: one item per ingredient line, grams
  scaled by `servings / template.servings`, PER-100g snapshots re-read from
  the foods row at log time (history frozen); the header keeps the v1 mirror
  contract (`meal_name = template.name`, `quantity = servings`,
  `unit = "serving"`, macros = the items-derived totals). The response is
  exactly the `POST /meals` shape (v2 fields included). Refusals: a line whose
  per-serving share exceeds the item grams bound, or an ingredient pointing at
  a stamped custom product invisible to the LOGGER, is a 422
  (`validation_error` / `invalid_food`) — fail closed, nothing written.
- **Per-user template-write budget (P6c, F-1 closure).** POST/PUT
  `/api/v1/templates` share the `TEMPLATE_WRITE_LIMITER` key
  `template-write:<uid>` — `TEMPLATE_WRITE_RATE_MAX` (default 30) per
  `RATE_LIMIT_WINDOW_SECONDS`, derived `Retry-After`, 429 `rate_limited`;
  `POST /templates/{id}/log` deliberately rides the diary path (legit logging
  is frequent), the admin global surface is not budgeted (single operator).
  Pinned by `tests/test_templates.py` (per-user isolation, verb sharing).
- **Quota** (private templates only; global rows never count): the effective
  limit is `users.max_private_recipes` when non-null, else
  `MAX_PRIVATE_RECIPES_DEFAULT` (default 500) — the column/field name predates
  the rename. A create at/over the limit is a **409 `quota_exceeded`**
  (`details.limit`). The count is check-then-insert, so two concurrent creates
  can briefly exceed it; lowering a limit never deletes existing templates.
- **Tenancy.** A foreign private template id is a **404, not 403**,
  byte-identical to a missing id, on every method — on the alias paths too.
  Global templates are readable by all but mutable only by an admin through
  the admin surface; a non-owner `PUT`/`DELETE` on a global template via
  `/templates` is a 404.
- **Ingredient visibility (review B1, P6a fix round).** Every template WRITE
  (`POST`/`PUT`, user and admin surfaces) validates `food_id`s against the
  CALLER's/ACTOR's custom-food visibility — a stamped foreign custom answers
  `invalid_food`, byte-identical to a nonexistent id (no existence oracle on
  dense ids; the admin-never-sees-user-data invariant extended to the food
  surface). Template READS mask what the viewer cannot see (only reachable
  for hand-written rows post-fix): the line keeps its structural fields
  (id, grams, position, the owner-supplied food_id) but ALL product content
  is gone — `food_description = "(removed food)"`, `per_100g`/`macros` read
  0 and the line contributes **0 to `totals`** (fail-VISIBLE: the broken
  template says so instead of lying). `POST /log` is fail-CLOSED instead: an
  invisible line refuses the whole log with `invalid_food` — masked zeros
  must never be snapshotted into the diary. UNSTAMPED custom rows (the live
  `Sample: Grilled chicken & rice` shape) render for everyone, exactly as
  they do today (production parity, pinned).
- **Ops note — custom-row deletability.** `template_items.food_id` is NO
  ACTION (pre-existing): a product referenced by a template cannot be deleted
  while the line lives. **P7d closed the user-facing half:** `DELETE
  /foods/{id}` retires the caller's OWN stamped custom (204), refusing with
  `food_in_use` (409, `details.template_ids`) while a template line pins it —
  so clean-up order is "free the My Meal, then delete". The admin/global
  content-delete route is still absent, and UNSTAMPED legacy rows belong to
  nobody (404 for every caller). `meal_items.food_id` (SET NULL) has no such
  pinning — diary history survives by design, byte-stable on the frozen
  snapshot (pinned: totals identical across the delete).
- **Analytics warning (units).** Backfilled/v1 lines carry their ORIGINAL
  unit text with `grams` = the count in that unit (`szt.` rows have grams ≈
  pieces) and a snapshot per 100 of THAT unit. Anything downstream multiplying
  by real mass MUST key on `unit ∈ {g, ml}` — treating `unit='sztuka',
  grams=3` as 3 g is a ~100× macro undercount. No server surface does this
  today; recorded for future exports/analytics (P6c+).

### Foods — OFF-aware reads (P2 contract freeze)

```http
GET  /api/v1/foods/search?q=&minCalories=&maxCalories=&page=&limit=&includeNutrients=
GET  /api/v1/foods/meta                      (newest swapped import_runs row)
GET  /api/v1/foods/{food_id}                 (any source from P2: off | fdc | custom)
GET  /api/v1/foods/barcode/{code}            (exact OFF barcode lookup)
POST /api/v1/foods/scan-miss   body {"code": "590…"}  → 202 {}
DELETE /api/v1/foods/{food_id}               (P7d) own stamped custom → 204
```

All six are bearer-auth routes (the global per-IP `/api` limiter applies);
the server never queries Open Food Facts at runtime (D1) — everything
answers from the imported tables. `/foods/meta` (P3) answers
`{import_batch, product_count, loaded_at}` from the NEWEST `swapped`
`import_runs` row (one SELECT; `rows_ready`/`finished_at` with
`started_at` fallback); all-null before the first import — the client's
template-hint chip stays silent and About shows no vintage line.

- **Wire shape.** Search items, the detail body and the barcode body use ONE
  builder. The legacy FDC column set comes FIRST and keeps its exact key
  order (`id, fdc_id, ndb_number, description, food_class, food_category,
  scientific_name, calories, protein, carbs, fat, [all_nutrients],
  food_portions, nutrient_conversion_factors, data_type, publication_date,
  is_historical_reference, created_at, updated_at` — `all_nutrients` only
  when `includeNutrients`); the frozen additive block follows in order:
  `language, source, source_id, brands, quantity_g, quantity_raw,
  nutriscore_grade, nova_group, vegan, vegetarian, allergens,
  portion_options, image_base, image_keys, image_urls, popularity,
  provenance, markets`.
  Old clients ignore the additions; a search item equals its `/foods/{id}`
  body (pinned by tests).
- **`fdc_id` nullability.** `fdc_id` stays the integer id for
  `source='fdc'` rows (the same CASE-guarded back-cast the compat view
  carried) and is **null for OFF/custom rows** — rows old clients never
  saw. The Flutter model already parses it as `int?`
  (`(j['fdc_id'] as num?)?.toInt()` in `app/lib/domain/models/food.dart`,
  verified while read-only for this phase), so no compatibility shim
  (faking `fdc_id = id`) is needed.
- **`description` / `language` are per-request.** The display row is
  resolved for the CALLER's language: user-lang → the product's main
  language (`origin_data->>'main_lang'`, coalesced to `en` — which keeps
  the legacy rule for FDC rows) → any real language → an `xx` row
  last-resort only (`xx` is OFF's unknown-language placeholder and is NEVER
  offered as a locale; P4 translations land as real-lang rows). `language`
  names the row shown so P3 can label fallbacks (journey invariant #4).
  The B1 "language never on the wire" rule is deliberately superseded here.
- **`portion_options`** is the canonical portions list
  (`[{key,label,grams,…}]`); keys are `100g`/`serving`/`package` (OFF
  pipeline) and `usda` (FDC rows, the 0007 mapping) — renderers must know
  all four (`off_rules.PORTION_KEYS`), values arrive only when the source
  carried them, never fabricated.
- **`image_base`, `image_keys`, `image_urls`.** OFF images are never
  imported; the server derives the CDN FOLDER from the barcode (pad to 13
  digits, then `^(...)(...)(...)(.*)$` — `316/893/001/0883`;
  EAN-8 pads to `000/001/856/2712`; rule verified against the live CDN
  2026-12-16 and the folder separator re-verified 2026-12-17 — a DASHED
  folder variant 404s; older doc copies here wrote it dashed, fixed) and emits
  it only when the row carries usable keys. Selected images exist ONLY as
  `<key>.<rev>.<size>.jpg`, with the PER-IMAGE revision (product-level
  `rev` does NOT work, re-measured 2026-12-17; rev-less 404, measured
  2026-12-16). The P2 KNOWN GAP is CLOSED by the close-out round: 02_normalize
  emits `foods.origin_data.image_files` = `[{key, rev}, ...]` (jsonb, same
  whitelist, priority order and cap as `image_keys`; `image_keys text[]`
  stays the cheap non-empty gate — a dedicated column was rejected: it
  would bump the migration head 05_load pins, and origin_data already
  hosts read-path fields like `main_lang`). The server turns base +
  image_files into the additive `image_urls` slot map — frozen keys
  `{front_400, front_200, nutrition_400, ingredients_400}`; a slot is a
  full URL only when the product carries that prefix WITH a rev, else
  null, and a product without any usable keys gets `image_urls: null`
  like `image_base`. P3 renders the map directly and never concatenates
  paths itself.
  Wire shape (one live-verified product; the folder is the
  slash-chunked 13-padded code, `...products/590/123/450/0001/`):

```json
"image_urls": {"front_400": "https://images.openfoodfacts.org/images/products/590/123/450/0001/front_pl.231.400.jpg",
                 "front_200": "https://images.openfoodfacts.org/images/products/590/123/450/0001/front_pl.231.200.jpg",
                 "nutrition_400": "https://images.openfoodfacts.org/images/products/590/123/450/0001/nutrition_pl.97.400.jpg",
                 "ingredients_400": null}
```

- **`provenance`** is `{source, source_updated_at, import_batch}` —
  `source_updated_at` is the source product's last-modified time in the
  repo-wide UTC wire format, `import_batch` names the loaded dump batch
  (`import_runs.batch`); both are null for FDC rows. Together with the
  About/Settings vintage display (P3) this is the ODbL
  currency/attribution story.
- **`markets`** lists the product's `product_markets` countries, primary
  market first — the barcode route's answer to "variant" codes (a 200-style
  code resolves to exactly ONE product; the client renders where it sells,
  the server never selects a variant).
- **Search semantics** (ranking, the lazy tier chain, the
  FDC-below-OFF popularity rule) are specified once in §6a "Food search";
  the envelope (`total`/`items`/`pagination`) is unchanged, including
  `total` = every product the chain can page through (all language tiers,
  calorie-filtered, deduped by product). **P4b client contract**: a query
  whose folded form contains no run of >=3 alphanumeric characters (2-char
  fragments, 'ła'→'la', punctuation like '---' or '!!!') returns
  `items=[], total=0` — the server short-circuits such trigram-less
  patterns; the type-ahead therefore holds a MIN LENGTH OF 3 (P5 SHIPPED:
  `FoodSearchController.isSearchable` gates sub-3 AND trigram-less input on
  both search surfaces, an inline `SearchMinLengthNotice` explains instead —
  test-pinned; `scripts/off/README` "Market enablement" (f)). One documented
  class gap (P5 review N4): the CLIENT gate accepts letters/digits of any
  script (`\p{L}\p{N}`), the SERVER trigram class is folded ASCII
  `[a-z0-9]{3,}` — a purely non-Latin query (Cyrillic/CJK/Arabic…) passes the
  client gate and returns empty server-side (fire-then-empty); benign — the
  short-circuit keeps it ms-cheap — accepted over duplicating unaccent
  client-side. Multi-word queries are word-order-insensitive token ANDs on
  the same text row.
- **Barcode route.** Validation runs BEFORE any DB probe via the shared
  `off_rules.normalize_barcode` (digits, 8–14, N9 junk rule — the same rule
  the P1 loader validates with, pinned equal by tests): malformed → 400
  `invalid_barcode`, details carries the trimmed input. A well-formed
  unknown code → 404 `unknown_barcode` with `details.code` = the normalized
  code (D2: the miss→prefill screen shows exactly what was scanned).
  Lookup is exact on `source='off' AND source_id` (partial index,
  EXPLAIN-pinned): the scanned width first, then its 0-padded GTIN-13
  equivalent (the dump stores UPC-A products padded), deterministic when
  both rows exist — padding is to 13 ONLY, so an 11-digit stored row is
  reachable at its exact width but NOT from an 8/10/12-digit probe.
  A product WITHOUT any `food_texts` row is invisible by construction
  (the display LATERAL collapses it, same as the legacy view) and answers
  as 404 `unknown_barcode` — P3 must render 'not in database', never a
  half-populated detail screen (pinned by tests).
- **Scan-miss capture (N2).** Body violations → the standard 422
  `validation_error` envelope; success inserts `(code, derived_market,
  created_at)` — `derived_market` from the caller's language via D4 — and
  NO user linkage (the table is anonymous by construction,
  admin-aggregate-only, never user-visible). Response is 202 + bare `{}`
  (bare domain objects; nothing to return). Per-user budget
  `SCAN_MISS_RATE_MAX` over `RATE_LIMIT_WINDOW_SECONDS` → 429
  `rate_limited` whose `Retry-After` is DERIVED (seconds until the
  oldest recorded hit leaves the window, window fallback; P2 close-out,
  replacing the under-promising constant 60) from a per-`user.id`
  `SlidingWindowLimiter`, the PAT-mint pattern. 90-day retention runs
  out-of-band: `scripts/off/07_prune_misses.sh` (cron scheduling lands in
  P5). Repeats are the signal — every capture is a plain insert.
- **Rate limiting** reuses the existing pattern: the global per-IP `/api`
  bucket covers search/detail/barcode; only scan-miss gets its own bucket
  (the only authenticated WRITE here). No per-token bucket exists or was
  added.
- The shared limiter EVICTS a key whose window has fully
  expired (empty deques are freed under the lock), so one-shot
  keys — attacker IPs, brute-forced usernames — cannot grow the
  counter dict without bound.

**P6a additions (frozen):**

```http
POST /api/v1/foods                       custom food (see below)      → 201
GET  /api/v1/foods/search?…&includeHistory=true                        → +history
GET  /api/v1/foods/history               (P6c) query-free recall      → {recent_items, past_meals, templates}
```

- **Custom foods (POST /foods).** Body `{name, calories (required, per 100 g),
  protein?, carbs?, fat?, fiber?, sugar?, brand?, portion?:{label, grams?}}`;
  lands as `foods(source='custom', source_id=<uuid7-ish hex>, origin_data
  {created_by, data_type:'Custom', …})` + a `food_texts` row in the CALLER's
  language (`origin='manual'`); optional `portion` becomes
  `portions:[{key:'serving',label,grams}]`. Response = the full enriched food
  wire row (search-item == detail-row). **Echo limitation (review N9, for
  P6b):** the frozen food wire carries NO top-level `fiber`/`sugar` keys
  (legacy + P2 additive blocks stay byte-identical) — both inputs ARE stored
  on the row and reach history via meal-item snapshots, but the POST /foods
  response does not echo them; a custom-food form keeps its own entered
  values for display instead of re-reading the response for these fields. Guards: per-user rate limit
  `CUSTOM_FOOD_RATE_MAX` over `RATE_LIMIT_WINDOW_SECONDS` (scan-miss pattern,
  derived `Retry-After`) and the template-style quota (the
  `users.max_private_recipes` override, else `MAX_CUSTOM_FOODS_DEFAULT`) →
  409 `quota_exceeded`.
- **Custom-food visibility (the one predicate).** `source='custom'` rows
  STAMPED with `origin_data.created_by` (only POST /foods stamps) are visible
  to their creator ONLY; everything else — off/fdc rows and UNSTAMPED custom
  rows (the 0010 legacy-Sample cohort, which production search already showed
  to everyone and which a SHARED template references) — stays shared exactly
  as pre-P6a. `off_rules.custom_visibility_sql` (single-row reads: detail,
  barcode enrichment, the v2 item snapshot lookup — foreign row = 404 /
  `invalid_food`) and `off_rules.hidden_custom_not_in_sql` (search chain: one
  NON-correlated initplan anti-join per leg, no per-candidate PK probe, the
  tier-chain plan shape untouched) are the single textual source; every leg
  carries the SAME predicate so the chain partition stays disjoint and
  `total`/`pagination` semantics are unchanged. Custom rows have
  `popularity NULL` → they rank after OFF hits of the same tier (NULLS LAST,
  the existing rule), never interleaved by ownership.
- **History fusion (includeHistory).** One round trip for the composer's
  recall surfaces; `history` is a NEW top-level key and the frozen
  total/items/pagination block is untouched (without the flag the response is
  byte-identical to the P2 contract). Sections (caps 10/5/5, 30-day window
  `HISTORY_*`): `recent_items` = distinct (label, unit, grams, food_id)
  signatures of the caller's logged lines ranked
  exact-fold-match → frequency → recency (each entry carries the frozen
  snapshot, so quick-add needs no second call). **The order is literal and
  deliberate: FREQUENCY first, recency only breaks ties** — a signature used
  15 times on day 20 of the window outranks one used 3 times yesterday. The
  final tie-break is fully deterministic (`label, food_id, grams`) so equal
  rows never reorder between calls (pinned in
  `tests/test_history_fusion.py`); `past_meals` = the caller's
  meals grouped by header name (header OR any item label token-matches q),
  each with its NEWEST instance id + items-derived totals — the Re-log
  target for `POST /meals/{id}/relog`; `templates` = own + shared templates
  by name (`templates.list_templates` — the same visibility rule, never
  another user's private row). All token-AND matching reuses the folded
  query + `trigram_tokens` rule (single source), so a trigram-less query
  yields empty sections, never a seq-scan. Ranking lives ONLY in
  `aggregate.history_*` / the templates domain; the search router composes.
- **Query-free history (GET /foods/history, P6c).** The composer shows its
  recent chips BEFORE the first keystroke; with history fused into the search
  that needed a client-side cache hack. This endpoint answers the SAME three
  section shapes (identical keys, same 30-day window, same rules) with no
  `q`: `tokens=None` means MATCH-ALL (rank = frequency → recency → label;
  the exact-match tier is a query concept and is absent), and the item cap
  widens to **12** (`HISTORY_OPEN_ITEMS_CAP`) because nothing competes with
  a query tier. Auth required, strictly per-caller, never global. Both
  surfaces compose from the ONE builder
  (`templates.build_history_sections` → `aggregate.history_*`), so the
  shapes cannot drift; the fusion caps stay 10/5/5 (frozen P6a contract).
- **Composer surface (P9 — client layout contract; wire unchanged).** The
  phone composer is a FULL-SCREEN pushed route (root navigator — the shell's
  nested branch Navigator would hide a page mounted under the tab; same
  reason the old sheet used `useRootNavigator`), the >=860 px web composer
  stays a centered dialog. Why full-screen: the ~92% bottom sheet minus the
  keyboard measured ~340 dp on the owner's phone, and the single stacked
  ListView put ~370 dp of chrome above the results — real answers rendered
  ZERO visible pixels. The budget is now pinned: header block (ONE header
  per P7a — title + close X + scan in one row; day·time·type folded into
  ONE tappable chip reusing `dayHint`/`composerTypeLabel`, with the
  disclosure toggle) → search field PINNED outside the scroll area →
  Flexible list LEADed by the header fields, then lines/sections → totals
  bar with lines — or, in EDIT mode (`editMeal` diary edits AND `templateEdit`
  My-Meal edits) at ZERO lines, with a DISABLED save and an "Add at least one
  item to save" hint: editing an existing stored thing never loses its
  decision surface — deleting a stored meal's or My Meal's last item is a
  state the user must see and undo, never a silently vanishing affordance
  (the server forbids an empty `items[]`; a delete-meal/template action
  stays pending owner decision). `create`/`templateCreate` at zero lines
  render NO bar — ~85 dp given back to the list. Meal name/Notes — the rarest
  inputs — hide behind an "Add name & notes" disclosure; the surface
  AUTO-REVEALS them when it OPENS with a stored value (edit-meal seed, draft
  restore), so an existing name is never invisible. Template mode keeps
  name+servings+description visible (name is required there). Those fields
  live at the LEAD of the LIST, not the pinned stack (small-window
  follow-up): pinned, the expanded block overflowed a 400x420 page under a
  200 dp keyboard by ~120 px in meal mode and 78 px in the template host; in
  the list the same surface degrades to a
  SCROLL — and a mid-scroll reveal animates the list back to the top so the
  revealed fields are onstage (`expandOpen` motion token; reduced motion
  JUMPS — `animateTo` asserts a non-zero duration). Empty-line hint rows are
  gone. Regression is pinned by RECT assertions at a 400x560 surface AND at
  412x915 with a simulated 300 dp `viewInsets` keyboard — deliberately NOT
  via `ensureVisible`, which scrolls widgets into view and passed the very
  bug this rework fixes — plus NO-EXCEPTION overflow probes at 400x420 with
  a 200 dp keyboard: the sheet (disclosure expanded) and the embedded
  template host.

### Generic food layer (P8 — USDA SR Legacy + FNDDS)

- **Why this exists.** Before P8 the catalog was 3.3M Open Food Facts products plus
  365 FDC rows (the Oct-2026 Foundation release only). OFF is barcode-driven, so it
  has no plain ingredients: searching `pomarańcz` returned branded juice boxes and the
  one real `Oranges, raw, navels` was unreachable. SR Legacy (7,793 frozen items,
  April 2018) + FNDDS (5,432 survey foods) supply that layer. All CC0 / public domain —
  no licence fee, no share-alike, unlike ODbL OFF data.
- **Write shape is unchanged**: `source='fdc'`, `source_id=str(fdcId)`, per-100 g
  macros, canonical `portions` with `key='usda'`, extras in `origin_data`. Measured on
  the imported rows: 13,224/13,225 carry all four macros (the exception is
  `Milk, human`, which has no nutrients in the source), 7,533 SR rows carry a
  gram-weight portion. fdcIds are `167512–175304` (SR) and `2705383–2710814`
  (FNDDS) — disjoint from the ids the 0007/0010 migrations produced, so the
  `(source, source_id)` CHECK and the ≤9-digit rule both hold.
- **`scripts/import_foods.py` grew two behaviours**: `detect_format` reads the
  `SRLegacyFoods` key, and `DISTRIBUTION_NOTE` drops the exact string
  `(Includes foods for USDA's Food Distribution Program)` from descriptions (57 rows).
  It is an exact-string rule on purpose — other trailing brackets are meaningful
  (`(Alaska Native)`, `(2% milkfat)`, `(Includes mini-muffins)`) and must survive.
- **Localisation is a separate, required step.** English names do not help a Polish
  query: `pomarańcz` shares no trigram with `Oranges, raw`, so an English-only import
  leaves search as broken as before. `scripts/translate_food_names.py` fills exactly
  the missing `food_texts` rows (source products that have `--base-lang` but not
  `--lang`), dedupes names, caches to `data/fdc/names_<lang>.json` (resumable, never
  re-spends tokens) and emits the translation-pass file: same top-level key, records
  with only `fdcId` + `description`. That shape is legal because an existing product's
  nutrients are never re-read — but it MUST be restricted to fdcIds that already exist,
  or a NULL-macro product is created. P8 spend: 13,590 products / 13,409 distinct
  names in 115 requests, 375k tokens (`qwen3.8-flash`, `--enable-thinking false`,
  `--max-tokens 8192`, batches of 100; thinking on and the 4,096 default cap each cost
  a full rerun — see `local/backup/p8-20261222/REHEARSAL.md`).
- **These rows have no image, no brand, no popularity.** Renderers must tolerate
  `image_urls={}`, `brands=null`, `popularity=null`; `quantity_g` is absent, so the
  portion chips come from `portions` only.
- **OPEN → IMPLEMENTED (owner approved the same day).** FDC popularity is
  NULL, so the documented `popularity DESC NULLS LAST` rule ranked every branded
  product above every generic one — written when FDC was a 365-row "supplement"
  (N6). With the generic layer present, that rule kept plain ingredients below
  the fold: measured on the clone for a `pl` user, `pomarańcz` 166th, `jabłko`
  343rd, `kiełbasa` 101st. Tier 0 now promotes at most two reference rows whose
  **first word is the query** (`_reference_gate`) ahead of the market tier; the
  gate is deliberately narrow because the two obvious alternatives were measured
  and rejected — a relevance-first tail surfaces never-scanned OFF rows named
  "Jogurt"/"Ser" above real products, and an unprefixed word match surfaces
  USDA's "Nutella sandwich on white bread" for `nutella`. Brand-intent queries
  (`nutella`, `coca cola`, `tymbark`, `wafle ryżowe`) are unchanged: the gate is
  false for them, so the tail degenerates to the old order. Spec in §6a.
  Related half of the same problem: neither user stored `preferences.language`,
  so tier 0 ran in the server default `en` — Settings now has a
  **Search language** picker (EN/PL) that patches only that key.

### Naming

- Wire JSON is **`snake_case`** (`meal_name`, `total_calories`, `created_at`).
- Dart fields are **`camelCase`** (`mealName`, `totalCalories`).
- The mapping happens in `fromJson`, by hand, at the model boundary. There is no
  automatic case converter and there must not be one — the translation is
  explicit and greppable.
- **Request bodies** are the one place a camelCase alias is tolerated, for
  backwards compatibility with pre-migration clients: `MealCreate`/`MealUpdate`
  accept both `meal_name` (canonical) and `mealName` (alias) via
  `pydantic.Field(alias=…)` + `model_config = ConfigDict(populate_by_name=True)`.
  Canonical is **`snake_case`**; new clients send `meal_name`. No new camelCase
  aliases may be added.

### Defensive parsing (Dart)

Every `fromJson` must survive a missing key, a `null`, and a wrong number type:

```dart
factory Meal.fromJson(Map<String, dynamic> j) => Meal(
  id: (j['id'] as num?)?.toInt() ?? 0,
  name: j['meal_name'] as String? ?? '',
  calories: (j['calories'] as num?)?.toDouble() ?? 0,
  notes: j['notes'] as String?,            // genuinely optional → nullable
);
```

- Numbers go through `(x as num?)?.toInt()` / `?.toDouble()` — never a bare cast.
  A JSON `400` may arrive as `int` or `double`.
- Booleans use `j['flag'] == true` so `null`/`0`/`"true"` all degrade to `false`.
- Required-but-missing scalars fall back to a neutral default; genuinely optional
  values stay nullable. `fromJson` never throws.
- Errors are surfaced, not swallowed: `describeError(DioException)` unwraps
  `data['error']['message']` and falls back to a per-`DioExceptionType` message.

---

## 5. Auth

- **JWT bearer, HS256.** `POST /api/v1/login` with `{"username","password"}`
  returns `{"access_token","token_type":"bearer","expires_in","user"}`, where
  `user` is the account object (see below). Clients send `Authorization:
  Bearer <token>` on every protected call.
- **Passwords:** PBKDF2-HMAC-SHA256, **240 000 iterations**, 16 random salt
  bytes, stored as `pbkdf2_sha256$<iters>$<salt_hex>$<dk_hex>`. Verification
  splits on `$` and compares with `hmac.compare_digest` — constant time.
  Never invent a second hashing scheme. Minimum length is one constant,
  `users.MIN_PASSWORD_LENGTH` (8), enforced on every entry point (self-change,
  admin reset, CLI, registration) — never re-derived per call site.
- **Multi-user, DB-backed (since B2).** Login authenticates against the
  `users` table by username — **not** against env settings. `ADMIN_USER` +
  (`ADMIN_PASSWORD_HASH` else `ADMIN_PASSWORD`) are read **once at startup** to
  seed exactly one bootstrap admin idempotently (no hash rotation on
  redeploy); they are the first-admin bootstrap only. Change that password
  after first login (docs/DEPLOY.md §6). Accounts carry `role`
  (`user`/`admin`) and `status` (`pending`/`active`/`suspended`, and `unconfirmed`
  until the address of a new account is proven, docs/EMAIL.md).
- **The account object** (`users.account_dict`, the ONLY wire shape for a user
  row) is `{id, username, email, email_verified, role, status, created_at, approved_at,
  suspended_at, max_private_recipes}` plus `meal_count` on the admin list. It
  is a whitelist: `password_hash` can never appear. `GET /api/v1/me` and the
  login `user` field both return it. This is an **additive** change to the
  pre-B2 `{"username"}` shape — `username` is unchanged and never goes away.
- **Per-request verification — do not trust token claims.** The JWT carries
  `sub` (username), `uid`, and `role`, but authorisation NEVER trusts them:
  tokens live up to 7 days, so a suspension or demotion after login would
  otherwise keep working until expiry. `deps.current_user` re-loads the
  account from the DB on **every** request (`users.load_for_auth`, one indexed
  PK lookup on the request's own pooled connection) and enforces the CURRENT
  `status`/`role`. Suspension kills already-issued tokens on the next request;
  demotion   strips admin immediately. **Do not cache this** — any TTL would
  reintroduce the exact staleness bug this avoids.
- **Identity claims are checked, not merely ignored.** `uid` is what selects
  the row to re-verify, so "never trusts the claims" cannot mean "never looks
  at them": when a token carries BOTH `uid` and `sub`, `users.load_for_auth`
  requires the resolved row's `username` to equal `sub`, and a disagreement —
  or a `uid` that is not an integer this server would ever have written — is a
  `401`, never a silent fallback to whichever claim was read first. Otherwise
  a holder of the signing key could mint `{"sub": "alice", "uid": <admin id>}`
  and be served the admin's identity. `decode_token` additionally passes
  `options={"require": security.REQUIRED_CLAIMS}` (`exp`, `iat`, `sub`), so a
  token with no expiry is rejected instead of being immortal. `uid`/`role` are
  deliberately NOT required: pre-B2 tokens lack them, and nothing trusts them.
  A test pins `REQUIRED_CLAIMS` to what `create_token` actually issues.

- **Personal Access Tokens (B8a) — the modern replacement for `dk_` keys.**
  A PAT is an opaque, per-user, revocable credential for external clients
  (scripts/curl). It shares the `Authorization: Bearer` header and is
  disambiguated by its `pat_` prefix (JWTs start `eyJ`). Format:
  `pat_` + base64url(32 random bytes); only a SHA-256 hex `token_hash` (and a
  short display `token_prefix`) is stored — a slow KDF is unnecessary for a
  256-bit random secret and would tax every authenticated request. The
  plaintext is shown **once**, in the create response, and never listed or
  logged. A PAT **never expires** (`expires_at` is reserved/NULL) and carries
  **full user access** (`scopes = '["*"]'`, not yet configurable). Minting
  requires the current password (re-auth) and is throttled per user.
  Authentication resolves the token to its owner via
  `tokens.authenticate_pat`, then performs the SAME per-request DB reload as a
  JWT — so **revocation is immediate** (the next request 401s),
  **suspension kills it on the next request** (`account_suspended`), and an
  admin's PAT inherits the owner's DB role (demotion strips admin power
  immediately). The token surface is user-only (`/api/v1/me/tokens`): an admin
  cannot see or manage another user's tokens, and there is no admin token
  route. Tokens are listed with `total` + `pagination` (default 50/max 100)
  because revoked rows are retained — the active-token cap bounds only active
  rows, not the history. A listed token's `active` is `revoked_at IS NULL AND
  (expires_at IS NULL OR expires_at > now())` (v1 never sets `expires_at`;
  the clause is forward-compatible), and `last_used_at` is refreshed only when
  the owner is `active` (a rejected suspended/pending request is not a use).
  Usage:
  `curl -H "Authorization: Bearer pat_..." https://host/api/v1/me`.
- **Non-`active` accounts get no token and no requests.** `pending`/`suspended`
  fail login with a distinct `403` (`account_pending`/`account_suspended`); a
  suspended user's in-hand token fails every request with `401`
  `account_suspended`. The client signs out and shows the server's message
  (`sessionNoticeProvider`) rather than looping on the 401.
- **Username-enumeration stance (deliberate).** Unknown-username and
  wrong-password logins return byte-identical `401`s, and the unknown-user
  path still runs one full PBKDF2 verification against a dummy hash, so login
  is neither a message-level nor a timing-level oracle. `pending`/`suspended`
  get distinct `403` codes — but only *after* the password is verified, i.e.
  only to someone who already holds valid credentials and needs to know why no
  token is issued. That residual disclosure is accepted; everything before the
  password check is uniform.
- **`require_admin`** (403 for non-admins, role from the DB row) guards the
  accounts-only admin surface under `/api/v1/admin/*`: list/create users,
  approve, suspend (with reason), reactivate, change role, set the
  `max_private_recipes` override, reset a password, read the audit log, and
  maintain the **global/shared template library** (`/admin/templates`,
  aliased from `/admin/recipes` for one release). The Flutter
  client renders this as a role-gated **Administration** screen with three
  tabs — accounts, shared templates and the audit log. It has no view of any
  user's diary, settings or private templates, and it hides the two
  server-rejected self-operations (suspend/change role) on the admin's own row.
- **Admin never sees user data (hard invariant).** An admin may edit accounts,
  ban, approve, read the audit log, and curate the shared template library — but
  must NEVER reach another user's meals, meal contents, settings, or **private
  templates**. Enforced structurally: `users.py` selects from
  `users`/`admin_audit_log` only (the single `meals` reference is a bare
  `COUNT(*)`, a non-content aggregate), admins hit the *same* per-user-scoped
  `/meals` and `/templates` endpoints as everyone else (seeing only their own),
  the `/admin/templates` handlers filter on `owner_id IS NULL` (a private id is a
  404), and there is no admin route addressing meal/setting/food content or a
  user's private template. The admin route surface is pinned by an enumeration
  allowlist test (`tests/test_tenancy.py`) so a careless future addition fails
  loudly.
- **Audit log.** Every account-changing admin action writes one
  `admin_audit_log` row (actor id, action from a fixed vocabulary, target id,
  timestamp, reason/detail) in the same transaction. Every global-template
  mutation writes one too (`template.create`/`template.update`/`template.delete`
  since P6a — pre-rename rows keep their historical `recipe.*` strings; readers
  accept both), `target_user_id` NULL) with the template id/name in the detail.
  Runtime-flag
  toggles are recorded the same way (`registration.enable`/
  `registration.disable`, `target_user_id` NULL, detail `enabled=true|false`).
  The detail never contains a password, hash, or token. CLI operations
  (`scripts/manage_users.py`) write the same rows with a NULL actor. Readable by
  admins via `GET /api/v1/admin/audit-log` — audit rows only, still no user
  data.
- **Self-service password change:** `POST /api/v1/me/password`
  (`{current_password, new_password}`) verifies the old password, enforces the
  minimum length, re-hashes. Required in practice because admins create the
  initial accounts. Existing tokens stay valid (stateless JWT) — suspension,
  not a password change, is the immediate kill switch. A reset by EMAIL is different:
  it raises `users.session_epoch`, which ends every JWT, and revokes PATs and OAuth
  grants (docs/EMAIL.md).
- **Self-service account deletion:** `POST /api/v1/me/delete`
  (`{current_password}`) → **204**. Same re-auth contract as the PAT mint: a
  wrong password is **403 `bad_current_password`** and deletes nothing; attempts
  are budgeted per user (`ACCOUNT_DELETE_RATE_MAX`, default 5 per
  `RATE_LIMIT_WINDOW_SECONDS`, **429 `rate_limited`**). The last active admin is
  a **409 `invalid_state`**; the delete locks every admin row, so two admins
  leaving at once cannot both pass that check. Only an `active` account can call
  it (a pending or suspended one has no session): the operator runs
  `manage_users.py delete` for those.
  - It reuses `users.delete_user`: meals and items, settings, profile, private
    templates, tokens and custom products all go in one transaction, and every
    JWT/PAT of the account is a 401 on its next request.
  - **Other people's templates never block it.** A foreign or global line on the
    account's custom product is dropped. That line was already masked with zero
    macros for everyone else and made the template impossible to log, so no total
    changes. (The CLI still refuses without `--force-detach`.) A template whose
    only line was dropped stays, empty, for its owner to edit or delete.
  - **Audit.** The `user.delete` row has no actor and reads
    `self-service user_id=<id> meals=… …`: id and counts, no username. The
    `detail` of earlier rows targeting the account is cleared as well, because
    `user.create` stores the username and `user.suspend` an admin's free text;
    action and time stay. This is the one exception to "audit history is
    immutable". A CLI deletion still records the username.
  - **What remains:** anonymous `scan_misses` rows (never linked to a user; no
    schedule for `07_prune_misses.sh` ships with the repo, only samples),
    server access logs (IP address and request URL, including food search text)
    and database backups, both for as long as the operator keeps them.
- **Self-registration is scaffolded but DISABLED by default, behind a
  PERSISTED runtime switch.** `REGISTRATION_ENABLED=false` is only the
  **startup default**: migration `0006_runtime_flags` seeds
  `app_runtime_flags.registration_enabled` from it once (never overwriting an
  existing row), and after that the stored override WINS across restarts.
  `app/runtime_flags.py` is the single resolver every caller uses — the flag-
  gated route, the public status read, and the admin control:
  - `GET /api/v1/registration/status` → `{"enabled": bool, "approval": "manual" |
    "automatic", "email_verification": bool, "password_reset": bool}`. Public,
    unauthenticated, always served whatever the switch says, `Cache-Control:
    no-store` from the `/api` middleware. It reveals ONLY those four — never
    who changed them, when, or why.
  - `GET` / `POST /api/v1/admin/registration` (admin, `require_admin`) →
    `enabled` and `approval` only. `POST` with `{"enabled": bool, "approval"?}` upserts the row and
    writes one `admin_audit_log` row (`registration.enable` /
    `registration.disable`, `target_user_id` NULL, detail `enabled=true|false`)
    in the SAME transaction; the in-process value is replaced only after the
    commit. Both routes touch no user data.
  While off, `POST /api/v1/register` answers `404` exactly like an unknown route
  and is absent from `/openapi.json` — the status endpoint is the ONLY disclosure
  of the state, never the register route. When enabled it creates a `pending`
  account that cannot log in until an admin approves it, or an active one when the
  approval mode is `automatic` (docs/REGISTRATION.md, update note). The captcha
  step is a documented stub (`users.verify_captcha`); email confirmation is optional
  (`EMAIL_VERIFICATION_REQUIRED`, docs/EMAIL.md) — **turn it on before opening sign-up to
  the public.** The resolved value is cached in-process (exact for the
  single-container deployment); multiple workers/replicas need a shared store or
  an invalidation signal first (docs/DEPLOY.md §9). Full design:
  docs/REGISTRATION.md.
- All comparisons that gate access (username, token, password) must be
  constant-time where a secret is involved.
- **Dropped and must not return:** `dk_`-prefixed API keys (replaced by the
  `pat_` Personal Access Tokens above), pairing codes, the `api_keys` /
  `pairing_codes` tables, `API_KEY_REQUIRED` open-mode, and the
  `POST /api/v1/auth/pair` endpoint.
- Rate limiting is mandatory, not optional. P6c: EVERY rate ceiling in
  `config.Settings` (`RATE_LIMIT_MAX`, `RATE_LIMIT_WINDOW_SECONDS`,
  `LOGIN_RATE_LIMIT_MAX`, `LOGIN_FAIL_THROTTLE_MAX`, `PAT_CREATE_RATE_MAX`,
  `ACCOUNT_DELETE_RATE_MAX`, `REGISTER_PER_IP_MAX`, `REGISTER_DAILY_MAX`, `SCAN_MISS_RATE_MAX`, `CUSTOM_FOOD_RATE_MAX`, `TEMPLATE_WRITE_RATE_MAX`)
  validates `ge=1` — a 0 budget would SILENTLY block every request in its
  class, so an invalid value fails startup rather than shipping a self-DoS.
  A global per-client-IP limit on
  `/api/v1`, a **stricter** per-IP limit on `POST /api/v1/login`, and a
  **per-username failed-login budget** (`LOGIN_FAIL_THROTTLE_MAX`) so a targeted
  brute force against one account is slowed even from many IPs (failures only;
  a success clears that username's counter). Registration shares the login
  budget under its own key space. All in-process (single container) by design;
  if the service is ever scaled out, move it to a shared store before adding
  replicas.
- **What one account can store** is bounded: `MAX_MEALS_PER_USER` (20 000; 409
  `quota_exceeded` on every way to add a meal, MCP included) with at most 50 items and
  2 000 characters of notes each, 500 custom foods, 500 templates, 20 active tokens and
  100 revoked ones. Scan misses are anonymous and limited by rate only.
- **The per-IP buckets key on the socket peer, never on a request header.**
  `deps._client_ip` reads `scope["client"]` and ignores `X-Forwarded-For` —
  but uvicorn rewrites `scope["client"]` *from* that header when proxy headers
  are on, and its default trusts `127.0.0.1`, so a directly published port
  would hand every limiter a client-chosen address. The trust boundary is
  therefore set where it can be enforced: `server/docker-entrypoint.sh` runs
  uvicorn with `--no-proxy-headers` unless the operator sets
  `TRUST_PROXY_HEADERS=true` **and** names the proxy in `FORWARDED_ALLOW_IPS`
  (it refuses to start if the latter is empty). Contract and failure modes:
  docs/DEPLOY.md §8.
- Security headers on every response (the `helmet` equivalent):
  `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`,
  `Referrer-Policy: no-referrer`.
- CORS origins come from `CORS_ORIGINS` (comma-separated). **Never** combine
  `allow_origins=["*"]` with `allow_credentials=True` — that pairing is invalid
  per the Fetch spec and unnecessary now that the web client is served
  same-origin from `server/static/`.

---

## 6. Database

Two profiles share this contract. Everything else in this document —
layering, response envelope, auth shape, naming, Riverpod idioms, Flutter
layout, quality gates, secrets — applies to both unchanged. The profiles
differ **only** here, by explicit owner decision: Diet Tracker is being
re-scoped into a production-ready multi-user suite on a shared Postgres
instance, while Helio stays deliberately single-user and embedded, where a
server database would buy it nothing. **Do not port Helio to Postgres, and do
not reintroduce sqlite into dietapp.**

### 6a. Diet Tracker (`dietapp`): PostgreSQL 17 — psycopg3 async + Alembic

Raw SQL through **psycopg 3** (async) on a `psycopg_pool.AsyncConnectionPool`.
No ORM, no query builder. **Alembic** owns the schema.

- **Why Postgres:** multi-user production on the owner's shared instance, and
  it retires a proven sqlite3 concurrency bug class (sync connections created
  in a threadpool dependency hopping workers → `ProgrammingError` 500s under
  concurrent load). With the async pool, connections never cross threads.
- **Schema isolation:** every object the app creates (tables, indexes,
  functions, `alembic_version`) lives in `DB_SCHEMA` (default `dietapp`),
  enforced by a per-connection `SET search_path` and schema-qualified
  migration DDL. `public` stays on the search_path *after* the app schema
  solely so pg_trgm/unaccent resolve wherever the DBA installed them; the app
  never creates anything in `public` and must never touch another project's
  objects. The schema name is validated as a plain SQL identifier.
- **Migrations:** hand-written SQL under `server/alembic/` (there is no ORM
  metadata to autogenerate from). Applied at **app startup** (lifespan →
  `app.db.run_migrations`) so compose, bare uvicorn, scripts, and tests share
  one code path. Idempotent: a fast-path revision check skips Alembic when
  already at head, and a `pg_advisory_lock` serialises overlapping redeploys.
  The CLI works too: `cd server && alembic upgrade head`. Migrations resolve
  deployment config through `app.config.Settings` — never hardcode a DSN or
  schema, never read app data.
- **Connection:** one pool opened/closed in the lifespan (autocommit,
  `dict_row`). Requests borrow via the async `db_conn` dependency — the
  pool's context manager always returns the connection, including on handler
  exceptions. Per-connection init: `search_path`, plus `statement_timeout`
  (`DB_STATEMENT_TIMEOUT_MS`, 0 disables; migrations run without it).
- **Types:** real Postgres types — `date`, `time`, `timestamptz`,
  `double precision`, `boolean`, `jsonb`, `bigint … GENERATED BY DEFAULT AS
  IDENTITY`. The **wire contract is unchanged**: the business layer
  serialises temporal values back to exactly the strings the sqlite TEXT
  columns emitted (`YYYY-MM-DD`, `HH:MM`, `%Y-%m-%dT%H:%M:%S` UTC).
- **No string-built SQL.** Bound `%s` parameters everywhere; the only
  interpolated text is whitelisted column names (`MEAL_COLUMNS`) and the
  validated schema identifier.
- **Food search (OFF-aware since P2; aliases since P4a):** `pg_trgm` +
  `unaccent`, *not*
  tsvector — postgres:17 ships no `polish` text-search config, and a
  multi-language food DB outgrows any single tsvector config. Normalisation
  is one IMMUTABLE SQL function `fold(text) = unaccent(lower(x))` shared by
  the query and **the match surfaces**: the GIN
  `ix_food_texts_name_trgm` over `fold(food_texts.name)` plus — P4a,
  migration 0009 — the GIN `ix_search_aliases_term_trgm` over
  `fold(search_aliases.term)` (+ `ix_search_aliases_lang`). The 0001 trio
  (description/food_category/scientific_name) is gone with the 0007 rebuild;
  the two partial origin_data GINs 0007 added backed only the retired
  `foods_legacy` bridge; migration 0008 (P3b) dropped the view and them with
  it. LIKE wildcards
  in user input are escaped, so hostile or odd queries match literally and
  can never 500. `generic_name` is a display field, not a match target — an
  extra GIN for it is a documented P3+ option if search quality asks.

  Ranking is per requesting user, over the product tables directly (the
  legacy UNION path through `foods_legacy` was deleted in P2). **Lazy
  segment chain** (plan §3, executed for the perf budget): tier 0 = products
  matching BY NAME in the user's language (one statement: user-language
  predicate pushed into the trigram scan, so `similarity()` runs only on the
  survivors — 398 of 3,930 candidate rows for `jogurt` on the 3.3M-product
  pl clone; per-query timings are pinned once, below, not inline). P4a adds
  the **alias segment** between tier 0 and the tail: when a page reaches
  past the user-language names, a second statement matches same-language
  `search_aliases` rows (category words from the OFF taxonomy's official
  translations) for products with NO user-language name match, ranked by
  the same tail keys (similarity over the folded term). Aliases are
  language-gated — a pl alias never matches for a de user — never extend
  the any-language tail, and the tail's NOT EXISTS pair excludes BOTH
  user-language surfaces, so the segments partition the candidates
  disjointly and ids never repeat. (The tier-0-UNION variant was built and
  MEASURED out of budget first: every search pays the full alias fan-out —
  clone jogurt 43→179ms, no-match 9→56ms — so name-sufficient searches
  must never touch `search_aliases`; the segment shape is the task's
  "cheap second branch".) Ranking consequence, pinned by tests: an
  alias-only product ranks after EVERY user-language name match and before
  any other-language row. If a page
  reaches past the alias segment too, the third statement continues with
  the any-language
  tail (its own order: the product's `main_lang` → any real language → an
  `xx` row last — 'xx' is OFF's unknown-language placeholder, never a
  locale), excluding products tier 0 already covers so the chain partitions
  the candidates disjointly and ids never repeat. Within a tier:
  **P8 reference promotion** (at most `foods.REFERENCE_PROMOTION` = 2 generic
  USDA-layer products, and only those whose FIRST WORD is the query — see
  `_reference_gate`; ranked exact → comma-modifier form → shortest → closest,
  computed in its own leg over the materialized rows so the predicate never
  runs on the 3.3M OFF candidates) →
  **D4 market boost** (products with a `product_markets` row for the
  language-implied market rank above the rest; an `en` — or unmapped — user
  has no market and the EXISTS is not even in the SQL; the map lives in
  `app/off_rules.LANG_MARKET`, deployment-extendable via `LANG_MARKET_MAP`
  (JSON env: merge over defaults, explicit `null` removes a pairing —
  enabling a market at P5 is one env entry, no code), and the per-request
  language is read from `user_settings.preferences.language` with the
  server default) → **`popularity DESC NULLS LAST`** → trigram
  **`similarity` DESC** (within that tier's matching rows) → **id** (total
  order, stable paging). `total` counts every candidate product across all
  tiers OR the user-language alias leg (product-DISTINCT, calorie-filtered) —
  unchanged contract semantics. FDC rows flow
  through the same path with their legacy fields; they carry NULL
  popularity, so outside that promotion an OFF product still ranks ABOVE an
  FDC one — intended (branded queries get branded answers; N6 keeps FDC
  searchable as the fallback it is). The promotion exists because that same
  rule made the imported ingredient layer unreachable: with the data present,
  `pomarańcz` still ranked the plain orange 166th for a pl user.

  **Read-path perf (close-out pass, honest):** the figures below are the
  verification tester's ENDPOINT-level numbers on a 4-core box, 3.3M
  products, pl user, `q=jogurt` page 1 — they SUPERSEDE the P2-recorded
  latencies, which did not reproduce on this hardware:

  * search page 1: endpoint p95 ~80–100ms, SQL p95 ~46ms (the per-request
    parsing/serialization tail is what pushes the endpoint past the ~70ms
    budget on 4 cores; the SQL budget itself holds);
  * barcode: endpoint p95 ~15–20ms, SQL <1ms (single indexed read);
  * deep fallback-chain pages scale with the ANY-language candidate count
    the rest statement similarity-sorts: ~180ms at 3.3k candidates,
    ~400ms at 5.7k, ~1.0s at 23k.

- **Search aliases (P4a), measured on the clone AND live after the
  close-out reload** (same 4-core box, 3,315,834 products + **2,036,815**
  aliases; per-(lang,term) top-K=1500 cap; tagifier mirrors OFF — accent
  fold + apostrophe→hyphen, `taxonomy_miss` drift counter 30,006 legacy
  tags): SQL `search_page` p50/p95 — `nabiał` 70/72 (the closed hole: total
  2,997), `jogurt` 99/110 (P2: 43 — the alias-aware `total` leg is the
  delta), `mleko` 41, `woda` 58, `twaróg` 15, no-match 8 (P2: 9 — zero tax,
  segment never runs), barcode 3 (untouched). **Budget honesty, A/B-
  attributed** (P2 names-only vs shipped, live DB): high-cardinality common
  tokens pay the chain-count alias leg ON TOP of the pre-existing
  deep-scale cost — `ser` 348→789ms, en `chocolate` 1540→2288, `pizza`
  289→409, en `yogurt` 441→547 (tester: first-hit `ser` 847ms, straddle
  pages ~330ms). The ≤~100ms claim therefore stands ONLY for pilot-shape
  page-1 queries (names fill tier 0: nabial 70, jogurt ~100, mleko 41,
  twaróg 15, no-match 8); 60k+-candidate tokens are the documented
  deep-scale class, now with explicit +0.4-0.75s attribution. Trigramless
  Levers if hot: per-term pre-aggregated counts, partial (lang, fold(term))
  GIN, total-lazy paging — plan §8, none built.
- **Token-AND + zero-trigram short-circuit (P4b close-out)**: every match
  leg (names AND aliases, all six statements) splits the folded query on
  non-alphanumerics and requires EVERY trigram-capable token (>=3 chars of
  [a-z0-9]) to hit the SAME row — 'jogurt naturalny' ≡ 'naturalny jogurt'
  (KPI replay on the clone: bigram queries with <5 results 18/117 → 12/117,
  p50 54→30ms, p95 356→188ms; the named zero-hit phrases now return 34 and
  9 products; single-word result sets and totals are unchanged). Tokens
  shorter than 3 chars contribute nothing (they cannot ride the GIN);
  sub-3-char fragments are dropped, never ANDed as seq-scan filters.
  A pattern with NO trigram-capable token short-circuits the WHOLE search
  to ([], 0) in the domain (before any candidate statement): the pre-P4b
  seq-scans measured '---' 18.3s, '!!!' 17.5s, 'ze' 5.9s, 'a' 12.8s on the
  clone and are now 3.4-4.5 ms each, total 0. Consequence — 1-2 char
  queries return EMPTY by contract; since P5 the CLIENT also never fires
  them (min-3 + trigram-capable gate with an inline notice, §4), so the
  short-circuit stays an honest server defense rather than a user-visible
  dead end; LIKE wildcards in user input can no longer reach any pattern
  at all (they are token separators; `escape_like` stays as
  defense-in-depth).

  Budget interpretation carried over from P2, restated against the pilot:
  at PL tier-0 volumes common tokens resolve inside tier 0 for the first
  pages, so deep pages are rare and the shipped chain is interactive for
  the pilot. If usage makes deep pages hot, the documented levers are a
  partial `(lang, fold(name))` GIN (tier predicates become index-only) or
  materializing the market boost — plan §8; neither is built.
- **Privileges.** The production target is a locked-down shared instance, so
  the least-privilege shape must work: a DBA pre-creates `DB_SCHEMA` and
  pre-installs `pg_trgm`/`unaccent`, grants only `USAGE, CREATE ON SCHEMA`,
  and the app then needs **no** `CREATE ON DATABASE`. `alembic/env.py` probes
  `pg_namespace` and runs `CREATE SCHEMA` only when the schema is absent —
  `CREATE SCHEMA IF NOT EXISTS` would still demand the database-level grant
  even with nothing to create. When a privilege genuinely IS missing (both
  extensions are *trusted* in PG 17, but still need `CREATE ON DATABASE`),
  migration raises `db.MigrationPrivilegeError`, `env.py` prints the exact SQL
  a DBA should run plus the role and database to run it for, and exits with
  `db.EXIT_PRIVILEGES` (2) — never a SQLAlchemy traceback with local file
  paths, never a silent limp to a runtime `function unaccent does not exist`.
  A migration that *refuses to run on the stored data* uses the sibling
  channel: the version script raises `db.MigrationDataError` with the problem
  rows and the fix, `env.py` prints it and exits with `db.EXIT_DATA` (3) —
  the transaction rolls back, so the database simply stays at its previous
  revision (0007's upgrade/downgrade preflights are the live case).
  Full contract: docs/DEPLOY.md §2.
- **Multi-user (live since B2).** `users` (bootstrap admin seeded at startup;
  login authenticates against the table), `meals.user_id NOT NULL` (**every**
  meal query is scoped to the authenticated user — list, get, summaries,
  create, update, delete; cross-tenant access returns **404, never 403**, so a
  foreign id is indistinguishable from a missing one), `user_settings` (row
  created with the account; served since B3 exclusively through
  `/api/v1/me/settings` — goals + an allowlisted `preferences` JSONB, merge
  semantics and bounds in §4), `templates` + `template_items` (B4 reusable
  meal templates, RENAMED from `recipes`/`recipe_ingredients` by 0012:
  `templates.owner_id` non-NULL is a user's private template, NULL
  is the admin-managed global library; macros are computed from `foods`, never
  stored; indexes on `templates(owner_id)` and `template_items(template_id)`),
  `meal_items` (P6a 0011: the composite meal lines — `meal_id` CASCADE,
  nullable `food_id` **SET NULL** (deleted products keep history via
  label+macro_snapshot), `position`, `label`, `grams` CHECK (0, 5000], free
  legacy `unit` text, `macro_snapshot` jsonb (per-100 macros + meta,
  CHECKed object) and `created_at` inherited from the meal on backfill;
  indexes `ix_meal_items_meal (meal_id, position)`, `ix_meal_items_food`,
  `ix_meal_items_label_trgm` (GIN over `fold(label)`, the history-fusion
  probe)),
  **History perf (P6c, N4 closed):** the recent-signature query used to take
  its per-group snapshot via `(array_agg(macro_snapshot ORDER BY …))[1]`,
  materializing the whole window's array per signature group. An intermediate
  rewrite (ranked CTE + LIMIT-1 LATERAL probe) measured ~0.5 s MEDIAN in the
  full-suite data state — the signature columns carry no equality index, so
  the per-group probes degraded with accumulated rows. The shipped form is
  ONE windowed pass: **DISTINCT ON (label, unit, food_id, grams) keeping the
  freshest row's snapshot, with count(*)/max(created_at) OVER the same
  partition** — a single ordered scan (Unique + WindowAgg in the plan), no
  array build-up and no per-group re-scan. Pinned two ways in
  `tests/test_history_fusion.py`: the SHIPPED SQL (shared builder
  `aggregate.history_recent_sql`) contains `DISTINCT ON` and no `array_agg`;
  its EXPLAIN shows `Unique` + `WindowAgg`. MEDIAN BUDGET (10k synthetic
  meal lines, match-all, full-suite data state): **< 0.6 s median over 5
  calls** of GET /foods/history — tightened from the P6a 1.0 s fusion smoke
  bound with honest headroom over the measured worst; the fusion's own
  median pin stays 1.0 s
  `personal_access_tokens` (B8a: per-user revocable API credentials for
  scripts/curl; only a display `token_prefix` and a SHA-256 `token_hash` are
  stored — never the plaintext; `ON DELETE CASCADE` with the account; indexes
  on `(user_id)` and `(token_prefix)`), and `users.max_private_recipes` (settable by admins; on create the effective
  quota is this override when non-null, else `MAX_PRIVATE_RECIPES_DEFAULT`
  (500) — a full quota is a 409 `quota_exceeded`, and lowering it never deletes
  rows).
  `admin_audit_log` records every account-changing admin action **and** every
  global-template mutation (`template.create`/`update`/`delete` since P6a —
  rows written before the rename keep their historical `recipe.*` action
  strings, audit history is immutable; readers accept both vocabularies).
  The `meals` flat columns (`meal_name`/`quantity`/`unit`/macro sums) are
  **DEPRECATED MIRRORS** kept current by every write path for the compat
  release (§4 matrix); 0011 made `quantity`/`unit` NULLABLE (composite
  headers have none), `meal_name`/`calories` stayed NOT NULL. A follow-up
  migration (post-P6c, after the alias window) drops them and turns the
  dual read items-only.
  Migration 0011's backfill (`snapshot = flat × 100 / quantity`) was
  REHEARSED on the 2026-12-19 production dump restore (`pg_dump -Fc` of
  LIVE prod at 0010, sha256 `b91cc20c9ca6c57b6463132841df34496d92b8c6a5a87b907900146d36c1dacb`
  — file left at `local/p6a_prod_0010.dump` for the P6c clone replay): all
  81 live meals converted, per-day 2-dp summary totals byte-parity for all
  29 (user,date) days × 6 macros, both templates + 7 lines intact and
  rendering, FK audit zero orphans, worded downgrade refusal on
  multi-item meals, byte-exact downgrade restore (the upgrade does not
  rewrite `meals`); 20/20 rehearsal checks green. The OFF loader (`scripts/off/05_load.py`) references
  the renamed `template_items` objects — its swap FK dance
  (`template_items_food_id_fkey` detach/re-add) matches 0012 exactly.
  `app_runtime_flags` (migration `0006`) is a small `key`/`value` table holding
  the admin-controlled overrides for process switches — v1 stores exactly
  `registration_enabled`, seeded from `REGISTRATION_ENABLED` once and updated by
  `POST /api/v1/admin/registration`; it holds no user content
  (`updated_by_user_id` is operator metadata, not an audit trail).
  Since migration 0007 `foods` is a **source-neutral product table**
  (`UNIQUE (source, source_id)`; `off`+barcode / `fdc`+fdcId / `custom`),
  per-language names live in `food_texts` (`UNIQUE (food_id, lang)`, origin
  `dump|translated|manual`), market membership in `product_markets`
  (`country`, `is_primary`), category-synonym aliases in `search_aliases`
  (migration `0009`, P4a: `(food_id, lang, term)` unique, `kind='category'`
  CHECKed, terms from the OFF taxonomy's official translations — the tier-0
  alias surface; see `scripts/off/README.md` "Search aliases"), the N2 miss
  log in `scan_misses` (anonymous by
  construction, 90-day TTL via `scripts/off/07_prune_misses.sh`, scheduled
  in P5) and import bookkeeping in `import_runs`. The old
  `foods.language` + `UNIQUE (fdc_id, language)` shape and the B6 plan built
  on it are retired — translations land as `food_texts` rows. Migration
  `0010` (owner ruling C, 2026-12-18) re-tagged the legacy-Sample seed
  cohort — 12 rows carrying negative legacy `fdc_id`, renumbered by the
  operator into the reserved band 999000001+ before the 0007 upgrade — from
  `fdc` to an honest `custom`, keeping `origin_data.legacy_fdc_id` +
  `retagged_reason` provenance; the read path already answers
  `fdc_id: null` for `custom` products (data-only: no shape change, the
  loader's CANONICAL pins hold from 0009 on). The
  `foods_legacy` compat view exposed the old column set to not-yet migrated
  readers during P1/P2; the bridge is retired in P3b — migration 0008 drops
  the view and its three FDC-only indexes (the partial origin_data GINs and
  the partial `ix_foods_source_fdc` btree, whose grep + pg_stat evidence the
  0007→0008 migration docstrings record). No runtime reader ever used them
  after P2.
- **OFF import pipeline (`scripts/off`, outside the app runtime).** Stages
  00–07 fetch the nightly Parquet dump, gate/normalise it, and COPY-swap it
  into a DEDICATED database — bulk loads must NEVER touch `dietapp-db/dietapp`
  (or `nextcloud-db`); production is only re-pointed at the pipeline at P5.
  The P1 benchmark settled the production load mechanics: index-build order
  **`pre`** wins for P5 (per the P1 report: build indexes on the staged
  tables and adopt them inside the atomic swap, so the live tables are never
  an index-less window for serving traffic, at a modest total-time cost vs
  `post`), and `05_load.sh` keeps re-measuring both orders with
  `--recreate` methodology. Data contract notes P2 honors (xx-as-placeholder,
  the 29,440-products main_lang gap, the N9 junk-code rule, GTIN width
  normalisation) live in `scripts/off/README.md`; the server-side rules are
  single-sourced in `app/off_rules.py` with pinned-equal copies. The P2
  image-rev gap is CLOSED in the close-out round (`pick_image_files` carries
  the per-image `rev` into `origin_data.image_files`; the API now emits the
  ready `image_urls` slot map, §4). Remaining flagged work: schedule
  `07_prune_misses.sh` (90-day scan-miss TTL) on the P5 cron pass, and the
  P4 follow-up list in `scripts/off/README.md`.
- Aggregate in SQL (`SUM`, `COUNT`, `GROUP BY`) rather than fetching rows and
  reducing in Python. Never issue one query per item in a range (N+1).
- **Derived values are not columns.** `meal_type` is computed at read time
  from `time` (see `MEAL_TYPE_BANDS`); it is never stored. Keep it that way.
- **Tests** run against a dedicated `<dbname>_test` database (created if
  missing, never the dev/prod one), migrated once per session, with
  `TRUNCATE … RESTART IDENTITY CASCADE` + admin re-seed per test. A running
  Postgres is a test prerequisite: `docker compose up -d db`.

### 6b. Helio (`zeveresp`): raw stdlib sqlite3 — unchanged by owner decision

- **Schema** lives in a single module-level `SCHEMA` string of
  `CREATE TABLE IF NOT EXISTS` / `CREATE INDEX IF NOT EXISTS` statements,
  applied with `conn.executescript(SCHEMA)`. `init_db()` must be
  **idempotent** — calling it twice is a no-op, and it closes its connection
  in a `finally`.
- **Migrations** are an **append-only** module-level `MIGRATIONS` list of
  `ALTER TABLE` strings, each executed inside
  `try: conn.execute(m) except sqlite3.OperationalError: pass` (the error
  means the column already exists). Never edit or delete an existing entry;
  never rewrite history that a deployed DB has already applied. A brand-new
  column appears in **both** `SCHEMA` (for fresh DBs) and `MIGRATIONS` (for
  existing ones).
- **Connection:** `os.makedirs(dirname(sqlite_path) or ".", exist_ok=True)` →
  `sqlite3.connect(path)` → `row_factory = sqlite3.Row` →
  `PRAGMA foreign_keys = ON`. Requests get a connection from the `db_conn`
  dependency, which closes it in `finally`. Handlers are sync `def`.
- **Types:** timestamps and dates are **TEXT**, never SQLite `DATETIME`
  numerics. Full timestamps use `"%Y-%m-%dT%H:%M:%S"` in **UTC**; calendar
  dates use `"YYYY-MM-DD"`; times use `"HH:MM"`. Booleans are **INTEGER 0/1**
  with a `CHECK (col IN (0, 1))` where practical.
- **No string-built SQL.** Every value is a bound parameter; FTS5 match
  expressions are escaped and bound, and FTS syntax errors degrade to an
  empty result instead of a 500.
- FTS5 external-content tables are mirrored explicitly by writers
  (`INSERT OR REPLACE INTO …_fts`).
- Derived values are never columns; aggregate in SQL; no N+1.

---

## 7. Riverpod 3 idioms

Riverpod 3 removed `StateProvider` and `StateNotifierProvider`. The rules:

- **State:** `class Foo extends Notifier<T>` with `T build() => …`, exposed as
  `final fooProvider = NotifierProvider<Foo, T>(Foo.new);`
- **Never** use `StateProvider` or `StateNotifierProvider` — they do not exist in
  Riverpod 3.
- **Async reads:** `FutureProvider.autoDispose` (add `.family` for parameterised
  reads). `autoDispose` keeps the graph from accumulating per-screen state.
- **Refetch with `ref.invalidate(provider)`, not `ref.refresh(provider)`.**
  Invalidate keeps the previous value on screen while the new one loads, so the
  UI doesn't flash back to a spinner and re-animate.
- **Dependency injection is constructor-based and overridden in tests:**

  ```dart
  class MealsNotifier extends Notifier<MealsState> {
    MealsNotifier([this._repo]);            // optional ctor param
    final MealRepository? _repo;
    @override
    MealsState build() => …;
  }

  ProviderScope(overrides: [
    repositoryProvider.overrideWithValue(FakeMealRepository()),
  ], child: const App());
  ```

  No `getIt`, no service locator, no singletons reached around the container.
- **Consumption in widgets:** `.when(loading: …, error: …, data: …)` for async
  providers; `ref.watch` in `build`, `ref.read` only inside callbacks.
- Providers live with the feature that owns them (`features/<x>/<x>_provider.dart`)
  unless they are app-wide (`core/`).

---

## 8. Pinned versions

| Component | Version | Notes |
|---|---|---|
| Python | **3.13** | Runtime, venv, CI, and `Dockerfile` (`python:3.13-slim`) all agree |
| FastAPI | `>=0.165.0` | |
| Uvicorn | `>=0.54.0` | `[standard]` extra |
| Pydantic | `>=2.14.4` | v2 API only — no v1 shims |
| pydantic-settings | `>=2.16.3` | |
| PyJWT | `>=2.15.1` | |
| mcp | `>=2.4.1` | official MCP SDK: `/mcp` transport + OAuth protocol handlers (docs/MCP.md) |
| psycopg | `>=3.2.0` | `[binary,pool]` extras — async driver + `psycopg_pool` |
| Alembic | `>=1.16.0` | migrations; async env.py |
| SQLAlchemy | `>=2.0.36` | `[asyncio]` — **Alembic env only**, never app queries |
| PostgreSQL | **17** | `postgres:17-alpine`; pg_trgm 1.6 + unaccent 1.1 required |
| pytest | `>=9.2.0` | |
| httpx | `>=0.29.0` | required by `TestClient` and the async concurrency tests |
| pytest-cov | latest | coverage gate |
| ruff | **`==0.17.6`** | exact pin; line-length 100, select `E,F,W`, ignore `E501` |
| Flutter | **3.50.3** | `stable` channel |
| Dart | **3.14.3** | ships with the Flutter pin |
| Gradle | **9.5.0** | `app/android/gradle/wrapper/gradle-wrapper.properties` |
| Android Gradle Plugin | **9.3.1** | `app/android/settings.gradle.kts` |
| Kotlin Gradle Plugin | **2.4.20** | `app/android/settings.gradle.kts` |
| SQLite | stdlib | Helio profile only; FTS5 must be enabled in the build (it is, on CPython 3.13) |
| Docker base | `python:3.13-slim` | |

Bump these deliberately, one at a time, and update this table in the same commit.
`ruff` stays an **exact** pin so lint output is reproducible across machines and CI.

---

## 9. Quality gates

All must pass before merge. Run from the repo root unless stated.

```bash
# Server (needs a Postgres 17 — the compose `db` service provides one on
# 127.0.0.1:5433; the suite uses a dedicated <dbname>_test database).
# A fresh clone has no .env, and postgres:17-alpine REFUSES to initialise with
# an empty password, so create one FIRST. `cp .env.example .env` is not enough
# on its own (POSTGRES_PASSWORD is blank there); gen_env.py fills strong random
# secrets into the gitignored .env.
python3 scripts/gen_env.py
docker compose up -d db
python3.13 -m venv .venv && . .venv/bin/activate
pip install -r server/requirements.lock   # exact, reproducible resolve

cd server
ruff check app tests alembic ../scripts    # zero findings
export DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp
# The SPA-serving tests (tests/test_web.py) need server/static/index.html.
# CI synthesises a minimal fixture; locally run `bash ../scripts/build_app.sh`
# once for the real bundle. Without it those two tests skip (the API is still
# fully exercised).
python -m pytest -q                        # all green
python -m pytest -q --cov=app --cov-fail-under=70   # >= 70% coverage

# Flutter (app/)
cd app
dart format --output=none --set-exit-if-changed .
flutter analyze --no-fatal-infos           # zero errors/warnings
flutter test --exclude-tags e2e            # unit + widget
# `flutter build web` writes app/build/web, NOT server/static/. Use the helper,
# which builds and rsyncs the bundle into the served directory.
bash ../scripts/build_app.sh

# Repo hygiene (both run in CI: .github/workflows/gitleaks.yml and the
# `docker` job in .github/workflows/ci.yml)
gitleaks detect --config .gitleaks.toml    # no findings
docker build -t dietapp-server ./server    # image builds
```

CI mirrors these gates (`.github/workflows/ci.yml`, `gitleaks.yml`,
`codeql.yml`, `security-audit.yml`). The server lint step includes `../scripts`,
the test run uses the pinned `server/requirements.lock`, and a minimal
`server/static/index.html` fixture is written before pytest so the SPA/deep-link
code path is always exercised rather than skipped.

Rules:

- **No merged code with a failing test or lint finding.**
- **Never weaken a test, a lint rule, or a coverage threshold to force a pass.**
  The 70% coverage floor is inherited from the legacy backend and is a floor, not
  a target — raise it, don't lower it.
- Every test file mirrors the module it covers (`app/foods.py` → `tests/test_foods.py`).
- Tests must be deterministic: no network beyond the local test database, no
  wall-clock dependence (inject `now=`), no reliance on leftover DB state.
  `conftest.py` provisions a dedicated `<dbname>_test` database, migrates it
  once per session, and truncates + re-seeds the admin user per test.
- A behaviour change ships with a happy-path test **and** at least one
  failure/edge-path test.
- `docker build` must succeed with an empty `server/static/` (only `.gitkeep`),
  and the app must serve the API correctly when no web bundle is present.

---

## 10. Secrets

- **Never commit a secret.** No tokens, passwords, PBKDF2 material, JWT signing
  keys, keystores, `key.properties`, TLS private keys, or `*.db` files.
- Configuration comes from the environment via `Settings` (pydantic-settings),
  which reads `.env` for local dev. In Docker, `.env` is supplied via
  `env_file:` / the secret store — never baked into an image layer.
- `.env` is gitignored. **`.env.example` is committed** and must list every
  `Settings` field with an empty or obviously-fake placeholder plus a comment
  explaining it. Adding a `Settings` field means updating `.env.example` in the
  same commit.
- Generate real values with `scripts/gen_env.py` (cryptographically random
  `JWT_SECRET`, 64 chars; `ADMIN_PASSWORD`, 16 chars). It is idempotent and
  refuses to overwrite without `--force`.
- Dev-insecure defaults (`JWT_SECRET="dev-insecure-secret"`,
  `ADMIN_PASSWORD="dev-admin-password"`) exist **only** so the app boots in a
  fresh checkout. They are allowlisted in `.gitleaks.toml` for that reason.
  **Never** deploy a container that still uses them: set `JWT_SECRET` and
  `ADMIN_PASSWORD`/`ADMIN_PASSWORD_HASH` explicitly.
- Never log a secret, a full token, a password, or a password hash. Log the
  username at most.
- `.gitleaks.toml` runs in CI (`.github/workflows/gitleaks.yml`, every push and
  PR). The allowlist covers `.env.example`, `docs/*.md`, `README.md`, and
  `server/app/config.py`, plus — reviewed and verified as non-secrets — agent
  plan markdown (`.cursor/plans/*.md`), a test fixture that embeds only fake
  passwords, and two B7-deleted paths (`Mobile_app.md` and the removed
  `frontend/.../crypto.test.js`) whose history-only contents are verified fake
  sample values. Anything else requires review before being added.
