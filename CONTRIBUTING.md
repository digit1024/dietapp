# Contributing & Code Quality

Diet Tracker is a **FastAPI + PostgreSQL 17** server with a **Flutter
(web + Android)** client. This file covers contributor workflow and the rules
that apply to *every* change.

> **The single source of truth is [`docs/STACK.md`](docs/STACK.md).** It defines
> the layering, API contracts, auth model, database rules, pinned versions,
> quality gates, and secrets policy. If this file and STACK disagree, STACK
> wins — fix this file. Do not duplicate STACK detail here; link to it.

`backend/` (Node/Express) and `frontend/` (React) are **legacy trees pending
removal** (migration phase A5). Do not add features to them. The live code is
`server/` and `app/` (the Flutter client was renamed from `mobile/` to `app/`;
there is no `mobile/` tree any more).

---

## 1. Stack at a glance

| Layer | Tech | Location | Tooling |
|-------|------|----------|---------|
| API | Python 3.12, FastAPI, psycopg 3 (async), Alembic, PostgreSQL 17 | `server/` | `ruff`, `pytest` (against a real Postgres) |
| Client | Flutter 3.47.8 / Dart 3.13.7, Riverpod 3, Dio | `app/` | `dart format`, `flutter analyze`, `flutter test` |

Layering is strict and enforced by convention (see STACK §2 and §3). Do not
reach across layers.

---

## 2. Quality gates (must pass before merge)

CI enforces these; run them locally for the layers you touch. A full, ordered
recipe (including the fresh-clone `.env` step, which is easy to miss) lives in
**STACK §9** — treat that as authoritative.

```bash
# Server (a Postgres is a prerequisite; `docker compose up -d db` after
# `python3 scripts/gen_env.py`)
cd server
ruff check app tests alembic ../scripts
python -m pytest -q --cov=app --cov-fail-under=70

# Client
cd app
dart format --output=none --set-exit-if-changed .
flutter analyze --no-fatal-infos
flutter test --exclude-tags e2e

# Repo hygiene
gitleaks detect --config .gitleaks.toml
docker build -t dietapp-server ./server
```

Rules:

- **No merged code with a failing test or lint finding.**
- **Never weaken a test, a lint rule, or a coverage threshold to force a
  pass.** The 70% coverage floor is a floor, not a target.
- Security workflows (CodeQL incl. Python + Actions, gitleaks, OSV/pip-audit,
  dependency review) must stay green.
- Commit lockfiles: `server/requirements.lock`, `app/pubspec.lock`,
  `backend/package-lock.json`, `frontend/package-lock.json`. CI installs from
  the pinned lock, not from floating `>=`.

---

## 3. Universal rules (all layers)

1. **Secrets never enter the repo.** No API keys, tokens, signing keys, PBKDF2
   material, keystores, or DB dumps. `.env` is gitignored; `.env.example` is the
   committed template. Generate real values with `scripts/gen_env.py`.
2. **No dead code, commented-out blocks, or debug logging** left behind.
3. **Fail loudly and consistently.** The server uses exactly one error
   envelope, `{"error": {"code", "message", "details"}}`, with `details` always
   present (STACK §4). Never leak stack traces, SQL, schema names, or file
   paths to clients. Success responses stay **bare objects** (no envelope).
4. **Smallest correct change.** Focused PRs over broad refactors mixed with
   features.
5. **Tests accompany behaviour changes** — a happy path plus at least one
   failure/edge path. Deterministic: no wall-clock, no leftover DB state.
6. **Keep dependencies minimal and pinned.** Bump `docs/STACK.md §8` and
   regenerate `server/requirements.lock` in the same commit as a deliberate
   dependency change.
7. **Naming:** Python `snake_case`; Dart `camelCase` fields/`PascalCase`
   classes, `snake_case.dart` files. Wire JSON is always `snake_case` (STACK §4).

---

## 4. Server (`server/`) — FastAPI + Postgres

Read STACK §2 and §6 first. The short version:

- **Layers:** `routers/` → `aggregate.py` / `foods.py` / `users.py` /
  `user_settings.py` → `db.py`. Routers contain no SQL and no business rules;
  domain modules never import FastAPI or see `Request`/`Response`. Handlers are
  `async def` and await every query (psycopg async pool).
- **No ORM in application queries.** Raw SQL with bound `%s` parameters. The
  only interpolated SQL is whitelisted column names and the validated schema
  identifier. SQLAlchemy exists *only* inside the Alembic env.
- **Auth:** JWT `uid`/`sub`/`role` claims are never trusted for authorisation —
  `deps.current_user` reloads the account from the DB every request (STACK §5).
  Do not cache it.
- **Multi-tenancy:** every meal/settings query is scoped to the authenticated
  user; cross-tenant access is `404`, never `403`. The admin surface is
  accounts-only and pinned by an allowlist test.
- **Migrations:** hand-written SQL under `server/alembic/versions/`, applied at
  startup. Never hardcode a DSN or schema.
- **Tests:** `pytest` against a dedicated `<dbname>_test` Postgres database
  (`conftest.py` provisions it). One test file mirrors one module.
  `server/tests/test_tenancy.py` and `test_auth.py` pin the security invariants —
  do not weaken them.

---

## 5. Client (`app/`) — Flutter (web + Android)

Read STACK §3 and §7 first. The short version:

- **Layering:** screens → Riverpod providers (`Notifier`/`FutureProvider`) →
  `data/repositories/` → `core/api/api_client.dart`. Widgets never call Dio;
  repositories never import widgets.
- **Riverpod 3 only:** no `StateProvider` / `StateNotifierProvider`. Invalidate
  to refetch (`ref.invalidate`), don't `ref.refresh` on screen.
- **Models** are immutable with hand-written `fromJson`; defensive parsing never
  throws. No code generation.
- **`shared_preferences` is a cache**, not the source of truth for server-owned
  settings; failures surface, they are not swallowed.
- **`flutter analyze` must be clean.** Prefer fixing a warning over `// ignore:`.

---

## 6. Security rules (non-negotiable)

- Keep the one error envelope free of stack traces, SQL, and secrets.
- Never widen CORS, remove rate limiting, or disable auth. The per-IP buckets
  key on the socket peer; the proxy-header trust boundary is explicit in
  `server/docker-entrypoint.sh` (STACK §5, DEPLOY §8).
- Do not log or commit tokens, passwords, hashes, signing keys, or DB dumps.
- Treat `security.py`, `deps.py`, `users.py`, and the auth/admin routers as
  security-sensitive: changes need focused tests.

---

## 7. Commits & PRs

- **One logical change per commit**, descriptive imperative subject
  (e.g. `Fix weekly summary date bounds`), matching existing history style.
- Reference the affected layer(s): server / app (and note when touching legacy
  trees).
- Include the commands you ran to verify the gates above.
- Do not mix formatting-only churn with behaviour changes.
- Never force-push shared branches or commit generated artifacts (`build/`,
  coverage, `server/static/` output).

---

## 8. Agent-assisted workflow (opencode)

A Code → Test → Review pipeline is configured under `.opencode/`:

| Agent | Mode | Role |
|-------|------|------|
| `workflow` | primary | Orchestrates the three phases and reports the outcome (never edits code itself) |
| `coder` | subagent | Implements the change per this document and STACK.md |
| `tester` | subagent | Adds tests and runs the per-layer quality gates |
| `reviewer` | subagent | Read-only review against this document; returns PASS / CHANGES REQUESTED |

Usage:

- Start the pipeline with the slash command:
  ```
  /workflow add cursor pagination to the foods search endpoint
  ```
  or select the **workflow** primary agent and describe the change.

The orchestrator caps review loops at two cycles and then reports unresolved
blockers instead of looping. It never weakens tests or lint to force a pass.
Agent/config changes require a restart of opencode to take effect.

---

## 9. Known gaps (improve when touched)

- Legacy `backend/` and `frontend/` trees remain until the A5 removal; their
  documentation is intentionally minimal here. `app/` is the live client.
- Keep `docs/STACK.md` authoritative. If a convention changes, update STACK.md
  and point to it from here rather than restating it in two places.
