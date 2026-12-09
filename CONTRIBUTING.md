# Contributing & Code Quality

This document is the canonical source of code quality rules for **Diet Tracker**.
It applies to all three layers — **backend** (Node/Express), **frontend** (React),
and **mobile** (Flutter). Follow it for every change.

---

## 1. Stack at a glance

| Layer | Tech | Location | Tooling |
|-------|------|----------|---------|
| API | Node.js 18+, Express 4, Sequelize, SQLite, Joi, Swagger | `backend/` | Jest + Supertest, Nodemon |
| Web | React 19, Vite 7, Recharts, PropTypes | `frontend/` | ESLint 9, Vitest + Testing Library |
| Mobile | Flutter 3.10+, Riverpod, go_router, Dio, Material 3 | `mobile/` | `flutter analyze`, `flutter_lints`, flutter_test, mocktail |

Architecture is layered in every stack: **routes → controllers → services → repositories → models**.
Do not skip layers or reach around them.

---

## 2. Quality gates (must pass before merge)

Run the gates for every layer you touch. CI (`.github/workflows/ci.yml`) enforces the same.

```bash
# Backend
cd backend && npm test && npm run test:coverage   # coverage threshold: 70% branches/functions/lines/statements

# Frontend
cd frontend && npm run lint && npm test -- --run && npm run build

# Mobile
cd mobile && flutter analyze && flutter test --exclude-tags e2e
```

Rules:

- **No merged code with failing tests or lint.**
- **No reduction of backend coverage below the 70% threshold** configured in `backend/jest.config.js`.
- **No new `flutter analyze` warnings or errors.**
- **Security workflows must stay green** (CodeQL, dependency review, OSV audit).
- Commit lockfiles (`package-lock.json`, `pubspec.lock`) — CI uses `npm ci` and reproducible installs.

---

## 3. Universal rules (all layers)

1. **Secrets never enter the repo.** No API keys, tokens, certs, or `diet.db` committed.
   Use `.env` (backend, see `.env.example`), OS keystore (mobile), and the encrypted
   client store (frontend). See section 6.
2. **No dead code, commented-out blocks, or debug logging** left behind. Backend uses
   `morgan` for request logs; frontend/mobile must not `console.log`/`print` in shipped paths.
3. **Fail loudly and consistently.** Use the established error/response shapes — never
   invent ad-hoc formats.
4. **Smallest correct change.** Prefer focused PRs over broad refactors mixed with features.
5. **Tests accompany behavior changes** — happy path plus at least the failure/edge path.
6. **Keep dependencies minimal and pinned.** New runtime deps need a clear justification;
   Dependabot keeps the rest current.
7. **Naming:** `camelCase` for JS/Dart variables & functions, `PascalCase` for classes and
   React/Dart components, `SCREAMING_SNAKE_CASE` for constants. Files: `PascalCase.js`
   for classes/repositories, `camelCase.js` for controllers/utils, `snake_case.dart` for Dart.

---

## 4. Backend (`backend/`)

**Language/modules:** ESM only (`"type": "module"`, `import`/`export`), Node 18+.

### Structure
- `routes/` — wire HTTP verbs to controllers only.
- `controllers/` — parse/validate request, call one service, shape the response. **No DB access.**
- `services/` — business logic; orchestrate repositories. **No `req`/`res`.**
- `repositories/` — all Sequelize queries. **No business rules.**
- `models/` — schema/field definitions only.
- `middleware/` — cross-cutting (`apiKeyAuth`, `errorHandler`, `logger`).
- `utils/` — pure helpers (`validators`, `pagination`, `apiKeyCrypto`).
- `config/` — constants, DB, Swagger.

### Rules
- **Async/await everywhere.** Wrap handlers in `try/catch` (or forward to `next(err)`);
  never leave unhandled promise rejections.
- **Errors:** go through `middleware/errorHandler.js`. Attach `err.statusCode` for expected
  failures. Use `HTTP_STATUS` from `config/constants.js` — no magic numbers.
- **Response contract:**
  - success → `{ "success": true, "data": ... }`
  - error → `{ "success": false, "error": "message", "code": "OPTIONAL" }`
- **Validate all input** at the controller boundary via `utils/validators.js` (Joi).
  Never trust `req.body` / `req.query`.
- **Pagination** must use `utils/pagination.js` helpers; keep offset and cursor behavior in sync.
- **DB access is parameterized** through Sequelize models/repositories — no string-built SQL.
  Raw SQL (e.g. FTS5) must use bound parameters.
- **Logging:** `morgan` for requests; use the existing logger. No `console.log` for business
  logic. Never log secrets or full API keys.
- **Document endpoints** with Swagger JSDoc (`config/swagger.js`) when adding/changing routes.
- **API keys:** store only SHA-256 hashes; keep the `dk_` prefix convention. Crypto lives in
  `utils/apiKeyCrypto.js` — do not reimplement.
- **Config via env**, read in `config/constants.js` with safe defaults; never hardcode ports/hosts.

### Testing
- Jest + Supertest, in-memory SQLite (`NODE_ENV=test`).
- One test file per module under `backend/tests/`, mirroring `src/` structure.
- Cover validation failures, auth on/off, pagination, and error responses.

---

## 5. Frontend (`frontend/`)

**Language:** JavaScript (JSX), ES modules, React 19 function components.

### Rules
- **Function components + hooks only.** No class components.
- **Every component declares `PropTypes`** (project uses `prop-types`, not TypeScript).
- **Lift shared logic into custom hooks** (`src/hooks/`), not duplicated effects.
  Respect the rules-of-hooks (`eslint-plugin-react-hooks` is enforced).
- **All HTTP goes through `src/services/api.js`.** Components/hooks never call `fetch` directly.
- **Keep components presentational where possible**; data fetching lives in hooks/services.
- **Co-locate styles:** `Component.jsx` + `Component.css` in the same folder, imported by the
  component. Reuse existing design tokens/Fluent conventions (`FLUENT2-DESIGN.md`,
  `CSS-CHANGES.md`).
- **ESLint is mandatory** (`npm run lint`). `no-unused-vars` is an error; keep the
  `varsIgnorePattern: '^[A-Z_]'` convention intact.
- **Auth & crypto:** use `src/auth/` (credentialStore, crypto, session). Never store the API key
  in plaintext; never log it. Only `AuthContext` exposes auth state.
- **Tests:** Vitest + Testing Library under `__tests__/`. Test user-visible behavior; prefer
  queries by role/text over test IDs.

---

## 6. Mobile (`mobile/`)

**Language:** Dart 3.10+, Flutter, Material 3.

### Rules
- **Obey `analysis_options.yaml`** (`flutter_lints`) — `flutter analyze` must be clean. Prefer
  addressing warnings over blanket `// ignore:`.
- **Layers stay separate:** `features/` (screens + providers) → `data/repositories/` →
  `core/api/` (`api_client`). Widgets never call Dio directly; repositories never touch widgets.
- **State:** Riverpod providers only (`flutter_riverpod`); no ad-hoc `setState` for shared state.
- **Models** (`domain/models/`) are immutable, with explicit `fromJson`/`toJson` and null-safe
  parsing. No `dynamic` leakage into UI.
- **Secrets** go through `flutter_secure_storage` / `core/auth`. `shared_preferences` is for
  non-secret local prefs (e.g. goals). Never hardcode keys or server URLs in shipped code —
  use `core/config/env.dart` / app settings.
- **Networking:** surface failures via `core/api/api_exception.dart`; no silent catches.
- **Build config:** cleartext HTTP is **local-dev only** (documented in `AndroidManifest.xml`).
- **Tests:** unit/widget tests in `test/`, E2E in `integration_test/` tagged `e2e`. Test meals must
  use the `E2E_` prefix and clean up via the API helper. Keep `flutter test --exclude-tags e2e`
  green.

---

## 7. Security rules (non-negotiable)

- `API_KEY_REQUIRED=false` is **development only**; do not ship it enabled by default in docs
  or production configs.
- Never widen CORS, disable Helmet, or remove rate limiting (`/api/v1`) without review.
- Keep the response error shape free of stack traces outside `NODE_ENV=development`.
- Do not log or commit: API keys, pairing codes, passwords, PBKDF2 material, or `~/.diet.db`.
- Treat auth/crypto modules (`backend/src/utils/apiKeyCrypto.js`,
  `frontend/src/auth/`, `mobile/lib/core/auth/`) as security-sensitive — changes need extra care
  and tests.

---

## 8. Commits & PRs

- **One logical change per commit**, descriptive imperative subject
  (e.g. `Fix weekly summary date bounds`), matching existing history style.
- Reference the affected layer(s) in the PR: backend / frontend / mobile.
- Include the commands you ran to verify the quality gates above.
- Do not mix formatting-only churn with behavior changes.
- Never force-push shared branches or commit generated artifacts (`dist/`, `build/`, coverage).

---

## 9. Agent-assisted workflow (opencode)

A Code → Test → Review pipeline is configured under `.opencode/`:

| Agent | Mode | Role |
|-------|------|------|
| `workflow` | primary | Orchestrates the three phases and reports the outcome (never edits code itself) |
| `coder` | subagent | Implements the change per this document |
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

## 10. Known gaps (improve when touched)

- Backend has **no ESLint config** yet — add one (ESM + Node) to match frontend rigor.
- Backend coverage is enforced at 70%; raise thresholds as the suite matures.
- Keep this file and the per-layer READMEs in sync when conventions change.
