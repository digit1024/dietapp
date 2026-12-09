# STACK — shared convention contract

This document is the **single source of truth** for how Diet Tracker is built.
It is deliberately repo-agnostic: the same contract is followed by the sibling
reference project **Helio** (`zeveresp`), which is the blueprint Diet Tracker was
migrated onto. When the two disagree, Helio's *shape* wins and this file records
the dietapp-specific deviations.

Audience: humans and agents making changes to `server/`, `app/` (Flutter),
`scripts/`, or CI. Read it before writing code.

`CONTRIBUTING.md` still governs commit/PR etiquette and the agent workflow; where
it describes the legacy Node/React stacks (removed in phase A5), this file wins.

---

## 1. Repo layout

```
dietapp/
├── server/                  # FastAPI backend (Python 3.12) — the only backend
│   ├── app/
│   │   ├── __init__.py      # __version__ — single source of truth for the API version
│   │   ├── config.py        # pydantic-settings Settings + lru_cached get_settings()
│   │   ├── db.py            # sqlite3 SCHEMA string, MIGRATIONS list, get_conn(), init_db()
│   │   ├── security.py      # password hashing + JWT encode/decode (no HTTP knowledge)
│   │   ├── deps.py          # FastAPI dependencies: db_conn, current_user, rate limits
│   │   ├── models.py        # pydantic request/response schemas
│   │   ├── aggregate.py     # pure business logic for the meals domain
│   │   ├── foods.py         # pure business logic for the food-search domain
│   │   ├── routers/         # thin HTTP: auth.py, meals.py, foods.py
│   │   └── main.py          # create_app() factory, middleware, exception handlers, SPA
│   ├── tests/               # pytest: conftest.py + test_*.py
│   ├── static/              # GENERATED — `flutter build web` output (gitignored)
│   ├── Dockerfile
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
├── scripts/                 # operational helpers (import, env generation, migrations)
├── data/                    # runtime sqlite DB (gitignored except .gitkeep)
├── docs/                    # STACK.md (this file) and friends
├── docker-compose.yml
├── .env.example             # documented template — never a real secret
├── ruff.toml  .editorconfig  .gitleaks.toml  LICENSE
└── CONTRIBUTING.md
```

Legacy `backend/` (Node/Express) and `frontend/` (React) are removed in phase A5.
Nothing new is added to them.

---

## 2. Server layering (strict)

```
routers/*.py  →  aggregate.py / foods.py  →  db.py
      ↓                     ↓
   deps.py             security.py
      ↓                     ↓
   models.py            config.py
```

| Layer | May import | Must not |
|---|---|---|
| `routers/` | `deps`, `models`, business modules, `fastapi` | Contain SQL. Contain business rules. |
| `aggregate.py`, `foods.py` | `db`, `config`, stdlib | Import `fastapi`. Know about `Request`/`Response`. |
| `db.py` | `config`, stdlib | Contain business rules. |
| `security.py` | stdlib, `jwt` | Import `fastapi` or `db`. |
| `deps.py` | `config`, `db`, `security`, `fastapi` | Contain SQL or business rules. |
| `models.py` | `pydantic` | Import `fastapi`, `db`, or business modules. |
| `config.py` | `pydantic_settings` | Import anything from the app except a deferred `__version__`. |

Business functions are **pure**: they take `(conn, settings, now=None, ...)` and
return plain `dict`/`list`/scalars. They never raise `HTTPException`; routers
translate a `None`/empty result into the right status code. The `now=None`
parameter exists so tests can pin time.

Routers are thin: read/validate input via pydantic, call **one** business
function, return its value. Handlers are **sync `def`** — FastAPI runs them in a
threadpool, which is the right model for blocking `sqlite3`.

No ORM. No SQLAlchemy. Stdlib `sqlite3` only, with bound parameters everywhere.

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
- `core/` is infrastructure: `core/api/`, `core/auth/` (secure storage),
  `core/config/` (env + `--dart-define`), `core/theme/`.
- **Shared presentational components** used by two or more features live in
  `lib/widgets/`. Components used by exactly one feature live in
  `lib/features/<x>/widgets/`. Do not promote a widget to `lib/widgets/` until a
  second caller exists; do not duplicate one that already is there.
- One codebase, two targets: `flutter build web` (served by `server/static/`) and
  `flutter build apk`. No web-only or Android-only forks of business logic.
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
  returns `{"access_token","token_type":"bearer","expires_in","user"}`.
  Clients send `Authorization: Bearer <token>` on every protected call.
- **Passwords:** PBKDF2-HMAC-SHA256, **240 000 iterations**, 16 random salt
  bytes, stored as `pbkdf2_sha256$<iters>$<salt_hex>$<dk_hex>`. Verification
  splits on `$` and compares with `hmac.compare_digest` — constant time.
  Never invent a second hashing scheme.
- **One admin user, from env.** `ADMIN_USER` + (`ADMIN_PASSWORD_HASH` if set,
  else `ADMIN_PASSWORD`). There is no users table and no registration.
- All comparisons that gate access (username, token, password) must be
  constant-time where a secret is involved.
- **Dropped and must not return:** `dk_`-prefixed API keys, pairing codes, the
  `api_keys` / `pairing_codes` tables, `API_KEY_REQUIRED` open-mode, and the
  `POST /api/v1/auth/pair` endpoint.
- Rate limiting is mandatory, not optional: a global per-client-IP limit on
  `/api/v1` and a **stricter** limit on `POST /api/v1/login` for brute-force
  protection. It is in-process (single container) by design; if the service is
  ever scaled out, move it to a shared store before adding replicas.
- Security headers on every response (the `helmet` equivalent):
  `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`,
  `Referrer-Policy: no-referrer`.
- CORS origins come from `CORS_ORIGINS` (comma-separated). **Never** combine
  `allow_origins=["*"]` with `allow_credentials=True` — that pairing is invalid
  per the Fetch spec and unnecessary now that the web client is served
  same-origin from `server/static/`.

---

## 6. Database

Raw stdlib `sqlite3`. No ORM, no query builder, no migrations framework.

- **Schema** lives in a single module-level `SCHEMA` string of
  `CREATE TABLE IF NOT EXISTS` / `CREATE INDEX IF NOT EXISTS` statements, applied
  with `conn.executescript(SCHEMA)`. `init_db()` must be **idempotent** — calling
  it twice is a no-op, and it closes its connection in a `finally`.
- **Migrations** are an **append-only** module-level `MIGRATIONS` list of
  `ALTER TABLE` strings, each executed inside
  `try: conn.execute(m) except sqlite3.OperationalError: pass` (the error means
  the column already exists). Never edit or delete an existing entry; never
  rewrite history that a deployed DB has already applied. A brand-new column
  appears in **both** `SCHEMA` (for fresh DBs) and `MIGRATIONS` (for existing
  ones).
- **Connection:** `os.makedirs(dirname(sqlite_path) or ".", exist_ok=True)` →
  `sqlite3.connect(path)` → `row_factory = sqlite3.Row` →
  `PRAGMA foreign_keys = ON`. Requests get a connection from the `db_conn`
  dependency, which closes it in `finally`.
- **Types:** timestamps and dates are **TEXT**, never SQLite `DATETIME` numerics.
  Full timestamps use `"%Y-%m-%dT%H:%M:%S"` in **UTC**; calendar dates use
  `"YYYY-MM-DD"`; times use `"HH:MM"`. Booleans are **INTEGER 0/1** with a
  `CHECK (col IN (0, 1))` where practical. Money-free REAL for quantities.
- **No string-built SQL.** Every value is a bound parameter. The only place a
  query is assembled dynamically is the FTS5 `IN (…)` placeholder list, which is
  built from `?` characters only. The FTS5 *match expression* is itself escaped
  (each `"` doubled) and passed as a **bound parameter**; FTS syntax errors are
  caught so a malformed query yields an empty result instead of a 500.
- **FTS5** virtual tables (`CREATE VIRTUAL TABLE … USING fts5(… content='foods',
  content_rowid='id')`) are external-content tables: they are not populated by
  triggers here, so writers must also
  `INSERT OR REPLACE INTO foods_fts(rowid, description, …)`. Creation is kept
  separate from the plain `executescript(SCHEMA)` path so repeated `init_db()`
  stays safe.
- **Derived values are not columns.** `meal_type` is computed at read time from
  `time` (see `MEAL_TYPE_BANDS`); it is never stored. Keep it that way.
- Aggregate in SQL (`SUM`, `COUNT`, `GROUP BY`) rather than fetching rows and
  reducing in Python. Never issue one query per item in a range (N+1).
- The runtime DB lives at `SQLITE_PATH` (`./data/diet.db` locally, `/data/diet.db`
  in Docker). It is gitignored and is a mounted volume.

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
| Python | **3.12** | Runtime, venv, CI, and `Dockerfile` (`python:3.12-slim`) all agree |
| FastAPI | `>=0.165.0` | |
| Uvicorn | `>=0.54.0` | `[standard]` extra |
| Pydantic | `>=2.14.4` | v2 API only — no v1 shims |
| pydantic-settings | `>=2.16.3` | |
| PyJWT | `>=2.15.1` | |
| pytest | `>=9.2.0` | |
| httpx | `>=0.29.0` | required by `TestClient` |
| pytest-cov | latest | coverage gate |
| ruff | **`==0.17.6`** | exact pin; line-length 100, select `E,F,W`, ignore `E501` |
| Flutter | **3.47.8** | `stable` channel |
| Dart | **3.13.7** | ships with the Flutter pin |
| SQLite | stdlib | FTS5 must be enabled in the build (it is, on CPython 3.12) |
| Docker base | `python:3.12-slim` | |

Bump these deliberately, one at a time, and update this table in the same commit.
`ruff` stays an **exact** pin so lint output is reproducible across machines and CI.

---

## 9. Quality gates

All must pass before merge. Run from the repo root unless stated.

```bash
# Server
python3.12 -m venv .venv && . .venv/bin/activate
pip install -r server/requirements.txt "ruff==0.17.6"

cd server
ruff check app                                  # zero findings
python -m pytest -q                             # all green
python -m pytest -q --cov=app --cov-fail-under=70   # >= 70% coverage

# Flutter (app/)
cd app
dart format --output=none --set-exit-if-changed .
flutter analyze --no-fatal-infos                # zero errors/warnings
flutter test                                    # unit + widget
flutter build web --release                     # produces server/static/

# Repo hygiene
gitleaks detect --config .gitleaks.toml         # no findings
docker build -t dietapp-server ./server         # image builds
```

Rules:

- **No merged code with a failing test or lint finding.**
- **Never weaken a test, a lint rule, or a coverage threshold to force a pass.**
  The 70% coverage floor is inherited from the legacy backend and is a floor, not
  a target — raise it, don't lower it.
- Every test file mirrors the module it covers (`app/foods.py` → `tests/test_foods.py`).
- Tests must be deterministic: no network, no wall-clock dependence (inject
  `now=`), no reliance on leftover DB state. `conftest.py` deletes the test DB
  and re-runs `init_db()` per test.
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
- `.gitleaks.toml` runs in CI; the allowlist covers `.env.example`, `docs/*.md`,
  `README.md`, and `server/app/config.py` — nothing else. Widening it requires
  review.
