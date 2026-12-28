# Diet Tracker

**Your calories, macros, and meals — on the web and on Android.**

A self-hosted, multi-user diet tracker: a **FastAPI + PostgreSQL** API and a
**Flutter** client (one codebase for web and Android). Log meals in seconds,
search a Food Data Central–style database, and see whether you’re on target for
the day or the week.

<p align="center">
  <img src="screenshot/Screenshot_20260601_200721.jpg" alt="Today screen — calorie ring, macros, meals by type" width="320" />
</p>

<p align="center">
  <em>Material 3 · daily goal ring · protein / carbs / fat · meals grouped by Breakfast, Snack, and more</em>
</p>

---

## Screenshots

| Today | Log meal | Week |
|:---:|:---:|:---:|
| <img src="screenshot/Screenshot_20260601_200721.jpg" width="240" alt="Today — daily summary and meal list" /> | <img src="screenshot/Screenshot_20260601_200708.jpg" width="240" alt="Log meal — food search" /> | <img src="screenshot/Screenshot_20260601_200740.jpg" width="240" alt="Week — 7-day calorie chart vs goal" /> |
| Daily ring, macros, swipe-friendly meal list | Food search with kcal per 100g | Bar chart vs your calorie goal · green on target · pink over |

| Date picker |
|:---:|
| <img src="screenshot/Screenshot_20260601_200757.jpg" width="240" alt="Date picker on Today screen" /> |
| Jump to any day — review or backfill history |

<p align="center">
  <img src="screenshot/Screenshot_20260601_200735.jpg" alt="Week view — alternate week with avg calories" width="480" />
  <br />
  <sub>Weekly summary: average kcal/day and “days on target” at a glance</sub>
</p>

---

## Why this project

| | |
|---|---|
| **Self-hosted** | Your data lives in your own PostgreSQL instance — no third-party diet SaaS |
| **One codebase, two targets** | The same Flutter client ships as a web bundle the server serves itself and as an Android APK |
| **Multi-user** | Every account’s meals and settings are isolated; admins manage accounts, never user data |
| **Fast food lookup** | Trigram search (`pg_trgm` + `unaccent`) over imported FDC-style foods |
| **Real auth** | Username/password login → JWT, re-verified against the database on every request |
| **Built for real use** | Meal types from time, weekly summary in one request, e2e tests against a real server |

---

## Stack

| Layer | Tech | Docs |
|-------|------|------|
| API | Python 3.12, FastAPI, psycopg 3 (async), Alembic, PostgreSQL 17 | [`docs/STACK.md`](docs/STACK.md), [`docs/DEPLOY.md`](docs/DEPLOY.md) |
| Client | Flutter 3.47 / Dart 3.13, Riverpod 3, Dio — web + Android | [`app/README.md`](app/README.md) |

```mermaid
flowchart LR
  subgraph clients
    Web[Flutter Web]
    App[Flutter Android]
  end
  API[FastAPI /api/v1]
  DB[(PostgreSQL 17)]
  Web --> API
  App --> API
  API --> DB
```

The web bundle is served **by** the API (`server/static/`), so there is no
separate front-end host and the API is same-origin.

---

## Features

### Tracking (implemented)
- Daily summary — calories, protein, carbs, fat, fiber, sugar
- Meals CRUD with meal type inferred from time of day
- Date navigation and historical days
- Weekly chart vs calorie goal (a single `GET` for 7 days)
- Per-user daily goals and UI preferences (theme, language, units, week start),
  synced to the server and cached on the device for offline use

### Food database (implemented)
- Search (`GET /api/v1/foods/search?q=`) over an imported FDC-style database
- Food detail with portions and per-100g macros
- Import pipeline: [`scripts/import_foods.py`](scripts/import_foods.py)

### Accounts and operations (implemented)
- Username/password login → JWT (`Authorization: Bearer …`)
- Account roles (`user`/`admin`), statuses (`pending`/`active`/`suspended`)
- Admin account management over `/api/v1/admin/*` (and the in-app
  Administration panel), plus the
  [`scripts/manage_users.py`](scripts/manage_users.py) CLI
- Every account change is written to `admin_audit_log`
- Personal API tokens under **Settings → API tokens**: create (with password
  re-auth, plaintext shown once), revoke one or all
- Health probe at `GET /healthz`; interactive OpenAPI docs at `/docs`
  (and the raw spec at `/openapi.json`)

### Recipes (implemented)
- Reusable meal templates built from the food database, with computed macros
- Private recipes per user plus a shared/global library maintained by admins
- **Recipes** tab with **My** / **Shared** segments, a debounced name search,
  offset pagination (every recipe is reachable), an editor with live macro
  preview, and log-to-diary
- `GET /api/v1/recipes` with `scope` (`all`/`private`/`global`), name search
  (`q`) and `page`/`limit`; per-ingredient macros in the response
- Per-user private-recipe quota (`users.max_private_recipes` override, else the
  server default), enforced on create with a `409 quota_exceeded`
- Log a recipe into the diary as a meal snapshot
  (`POST /api/v1/recipes/{id}/log`)

### Administration (implemented)
- Role-gated **Administration** panel: account management (create, approve,
  suspend/reactivate, role, quota, password reset), curating the shared recipe
  library, and the audit log
- Admin-only access is enforced by the server on every `/api/v1/admin/*` call;
  the panel never shows another user's diary, settings or private recipes

### Still pending (do not rely on these yet)
- **Food translation pipeline** (B6)
- **Self-registration**: scaffolded but **disabled by default**
  (`REGISTRATION_ENABLED=false`). While off, `/api/v1/register` answers exactly
  like an unknown route. Its captcha step is still a stub
  ([`docs/REGISTRATION.md`](docs/REGISTRATION.md)). Before opening it to the public, turn on
  email confirmation ([`docs/EMAIL.md`](docs/EMAIL.md)), which also enables password reset.

The legacy Node/React stack and its deployment scripts were removed in B7;
`server/` and `app/` are the only runtimes.

---

## Quick start

### Prerequisites

- Docker + Docker Compose (bundled PostgreSQL 17 and server), or a reachable
  PostgreSQL 17 for host-side development
- Flutter 3.50.3 / Dart 3.14.3 (`stable`) only if you are building the client

### Run the stack (bundled Postgres)

```bash
python3 scripts/gen_env.py        # writes a gitignored .env with random secrets
docker compose up -d --build      # Postgres 17 + FastAPI; migrates at startup
curl -sf http://localhost:8000/healthz
```

`gen_env.py` prints the generated `ADMIN_PASSWORD`; it is the **bootstrap
admin** (first login). Change it after signing in (`POST /api/v1/me/password`,
or `python3 scripts/manage_users.py reset-password admin`). Login authenticates
against the database, not the environment — see [`docs/DEPLOY.md`](docs/DEPLOY.md).

- API + web client: <http://localhost:8000/> (the web UI appears once a bundle
  has been built) · docs: <http://localhost:8000/docs>
- Postgres is published on **127.0.0.1:5433** (loopback-only, off the default
  port so it coexists with any other Postgres).

Serve the real Flutter web bundle at `/`:

```bash
bash scripts/build_app.sh         # flutter build web → server/static/
```

### External PostgreSQL

Point `DATABASE_URL` at your instance in `.env` and start only the server:
`docker compose up --no-deps server`. The full privilege/migration contract is
in [`docs/DEPLOY.md`](docs/DEPLOY.md) §2.

### Android

```bash
cd app
flutter pub get
flutter run -d <device-id>
```

| Device | Server URL |
|--------|------------|
| Emulator → host PC | `http://10.0.2.2:8000` |
| Physical device (same LAN) | `http://<your-LAN-IP>:8000` |

The native default is `http://10.0.2.2:8000`; override with
`--dart-define=DIET_SERVER=http://<host>:8000` (release builds accept only `https://`), or change it at runtime in
**Settings → Server URL**. Full client setup: [`app/README.md`](app/README.md).

---

## Multi-user tenancy model

- **Login:** `POST /api/v1/login` with `{"username","password"}` returns a JWT
  bearer token and the account object. The token carries `sub` (username) and
  `uid`, but **authorisation never trusts the claims**: every request reloads
  the account from the database and enforces the current status and role.
  Suspension or demotion therefore takes effect on the next request.
- **Personal Access Tokens:** scripts and external clients can mint a
  revocable, never-expiring credential (`pat_...`) at `POST /api/v1/me/tokens`,
  which requires the current password. The plaintext is shown once; only a hash
  is stored. Send `Authorization: Bearer pat_...` exactly like a JWT — the
  owner's account is re-verified from the database on every request, so
  revocation and suspension take effect immediately. Tokens are user-only; an
  admin can never see or manage another user's tokens.
- **Isolation:** every meal and settings query is scoped to the authenticated
  user. Cross-tenant access returns **404, never 403**, so a foreign id is
  indistinguishable from a missing one.
- **Admin surface is accounts and the shared library.** Admins may create,
  approve, suspend, reactivate, re-role, reset passwords, read the audit log,
  and curate the shared recipe library. There is **no** route — admin included —
  that addresses another user’s meals, meal contents, settings, or private
  recipes. This is pinned by an allowlist test.
- **Accounts are created by an admin** (API or CLI); public self-registration is
  disabled by default (see Still pending above).
- **Settings** (`GET/PUT /api/v1/me/settings`) are own-surface only, with
  per-key merge semantics for preferences. The Flutter client caches them on the
  device as an offline fallback; the server is the source of truth.

The full contract lives in [`docs/STACK.md`](docs/STACK.md) §4–§5.

---

## API cheat sheet

Base: `http://localhost:8000/api/v1` · Interactive docs: `/docs`

| Method | Path | Auth |
|--------|------|------|
| GET | `/healthz` (outside `/api/v1`) | No |
| POST | `/login` | No |
| GET | `/me` | Yes |
| POST | `/me/password` | Yes |
| GET/POST | `/me/tokens` | Yes (JWT or PAT) |
| DELETE | `/me/tokens/{id}` | Yes (JWT or PAT) |
| POST | `/me/tokens/revoke-all` | Yes (JWT or PAT) |
| GET/PUT | `/me/settings` | Yes |
| CRUD | `/meals`, `/meals/{id}` | Yes |
| GET | `/meals/summary/{date}` | Yes |
| GET | `/meals/summary/weekly?end=YYYY-MM-DD&days=7` | Yes |
| GET | `/foods/search?q=` | Yes |
| GET | `/foods/{id}` | Yes |
| GET/POST | `/recipes` | Yes |
| GET/PUT/DELETE | `/recipes/{id}` | Yes |
| POST | `/recipes/{id}/log` | Yes |
| — | `/admin/*` (accounts, shared recipes, audit) | Admin |

Success responses are bare domain objects; failures use one envelope,
`{"error": {"code", "message", "details"}}`.

**Example — log in and create a meal:**

```bash
TOKEN=$(curl -s http://localhost:8000/api/v1/login \
  -H 'Content-Type: application/json' \
  -d '{"username":"admin","password":"<ADMIN_PASSWORD>"}' | jq -r .access_token)

curl -X POST http://localhost:8000/api/v1/meals \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "date": "2024-01-15",
    "time": "12:30",
    "meal_name": "Chicken salad",
    "quantity": 1,
    "unit": "serving",
    "calories": 350,
    "protein": 40,
    "carbs": 20,
    "fat": 15
  }'
```

---

## Project layout

```
dietapp/
├── server/           # FastAPI API, Alembic migrations, tests (Postgres-backed)
├── app/              # Flutter client (web + Android)
├── scripts/          # gen_env.py, build_app.sh, import_foods.py, manage_users.py
├── docs/             # STACK.md, DEPLOY.md, REGISTRATION.md
├── screenshot/       # App screenshots (see gallery above)
├── docker-compose.yml
├── CONTRIBUTING.md   # Code quality rules, conventions, and quality gates
└── README.md
```

---

## Testing

```bash
# Server (needs a Postgres 17; `docker compose up -d db` after gen_env.py)
cd server
ruff check app tests alembic ../scripts
export DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp
python -m pytest -q

# Client
cd app
dart format --output=none --set-exit-if-changed .
flutter analyze
flutter test --exclude-tags e2e
```

The e2e suites are tagged `e2e` and need a running server; see
[`app/README.md`](app/README.md#tests). Coding rules, conventions, and the full
set of quality gates (including coverage and secret scanning) are in
[`CONTRIBUTING.md`](CONTRIBUTING.md) and [`docs/STACK.md`](docs/STACK.md) §9.

---

## License

MIT
