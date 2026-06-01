# Mobile App — Development Plan (Android / Flutter)

**Status:** Planning document · **Platform:** Android only · **Backend:** Node.js / Express (`/home/digit1024/proj/dietapp/backend`)  
**Last reviewed:** 2026-06-01

---

## Executive summary

Build a **Material 3 Flutter Android** diet-tracking app that talks to the existing **Express + SQLite** API. The backend already exposes meals CRUD, daily summaries, and Food Data Central search; it has **no authentication today**. This plan adds **API key auth**, a **clean Flutter architecture**, **UX flows**, and **phased delivery** so you can execute step-by-step with an agent.

| Area | Current state | Plan direction |
|------|---------------|----------------|
| Backend stack | Express.js, Sequelize, SQLite (`~/diet.db`) | Add API key middleware + admin issuance |
| Auth | None (open API) | API keys; optional pairing endpoint |
| Food API | Implemented (`/api/v1/foods/*`) | Mobile search + meal logging |
| Weekly progress | Frontend fetches N× daily summaries | Dedicated weekly endpoint (Phase 4) |
| Mobile | Flutter app scaffolded (`mobile/lib/`, Riverpod, go_router) | Phases 0–7 implemented |

**Related docs**

| Document | Path |
|----------|------|
| Database schema (foods) | `/home/digit1024/proj/dietapp/backend/DATABASE_SCHEMA.md` |
| Food API design | `/home/digit1024/proj/dietapp/backend/FOOD_API_DESIGN.md` |
| Food implementation | `/home/digit1024/proj/dietapp/backend/FOOD_IMPLEMENTATION_GUIDE.md` |
| API overview | `/home/digit1024/proj/dietapp/README.md` |
| Backend README | `/home/digit1024/proj/dietapp/backend/README.md` |

---

## 1) API key authorization design

### 1.1 Current backend reality (not Rust)

The active backend is **Node.js / Express** with:

- **Routes:** `/home/digit1024/proj/dietapp/backend/src/routes/mealRoutes.js`, `foodRoutes.js`
- **Prefix:** `API_PREFIX = '/api/v1'` in `/home/digit1024/proj/dietapp/backend/src/config/constants.js`
- **Middleware today:** `helmet`, `cors`, `requestLogger`, `errorHandler` — **no auth** (`/home/digit1024/proj/dietapp/backend/src/app.js`)
- **Env:** `PORT`, `NODE_ENV` only (`/home/digit1024/proj/dietapp/backend/.env.example`)
- **Response shape:** `{ success, data?, error? }` (matches `/home/digit1024/proj/dietapp/frontend/src/services/api.js`)

Root README lists “User authentication” as a future item; mobile is the driver to implement it.

### 1.2 Threat model (single-user / home server)

| Risk | Mitigation |
|------|------------|
| LAN/WAN exposure without auth | Require API key on all `/api/v1/*` except health + pairing |
| Key leakage from device | Android Keystore + `flutter_secure_storage`; never log keys |
| Key leakage from logs | Hash keys at rest; log only key prefix (`dk_…abc`) |
| Replay on HTTP | **HTTPS required** in production (`HTTPS_ENABLED` in `/home/digit1024/proj/dietapp/backend/src/server.js`) |
| Stolen key | Revocation list; rotation without downtime |

**Scopes:** Start **without scopes** (one key = full API). Add scopes only if you later support admin vs read-only keys:

| Scope | Endpoints |
|-------|-----------|
| `meals:read` | GET meals, summary |
| `meals:write` | POST/PUT/DELETE meals |
| `foods:read` | GET foods search/detail |
| `admin` | POST/DELETE keys (server CLI only) |

### 1.3 Proposed data model (SQLite)

New table `api_keys` (add migration alongside existing Sequelize patterns):

```sql
CREATE TABLE api_keys (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  key_prefix TEXT NOT NULL,           -- e.g. "dk_a1b2" (first 8 chars for lookup)
  key_hash TEXT NOT NULL UNIQUE,      -- SHA-256 of full secret
  label TEXT,                         -- "Pixel 8 - Diet App"
  scopes TEXT DEFAULT '["*"]',        -- JSON array; ["*"] = full access initially
  created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
  last_used_at DATETIME,
  revoked_at DATETIME                 -- NULL = active
);
```

Optional `devices` table if you want pairing metadata (name, last_seen) — defer to Phase 2.

### 1.4 Key format and headers

**Generation (server-side only):**

```
dk_<32 bytes base64url>   →  example: dk_xK9mP2nQ7vR4sT1uW8yZ3aB6cD0eF5gH
```

Store `key_hash = SHA-256(full_key)`, expose `key_prefix` for support lookups.

**Client request header (choose one, document in Swagger):**

| Header | Value | Notes |
|--------|-------|-------|
| `Authorization` | `ApiKey dk_xK9m…` | Preferred; aligns with common patterns |
| `X-API-Key` | `dk_xK9m…` | Alternative for simple clients |

**Public routes (no key):**

| Route | Purpose |
|-------|---------|
| `GET /health` | Probes, Play pre-checks |
| `POST /api/v1/auth/pair` | Exchange one-time pairing code for API key (Phase 2) |

All other `/api/v1/*` → `401` without valid key.

### 1.5 Express middleware (new files)

```
/home/digit1024/proj/dietapp/backend/src/
├── middleware/
│   └── apiKeyAuth.js      # validate header, attach req.apiKey
├── models/
│   └── ApiKey.js
├── repositories/
│   └── ApiKeyRepository.js
├── services/
│   └── ApiKeyService.js
└── routes/
    └── authRoutes.js      # optional pairing
```

**Pseudologic (`apiKeyAuth.js`):**

1. Skip if path is `/health` or `/api/v1/auth/pair`.
2. Parse `Authorization: ApiKey <token>` or `X-API-Key`.
3. Lookup by prefix → verify hash → check `revoked_at`.
4. Update `last_used_at` (throttle: e.g. once per 5 min).
5. On failure: `401` with `{ success: false, error: "Invalid or missing API key", code: "UNAUTHORIZED" }`.
6. On success: `next()`.

Wire in `/home/digit1024/proj/dietapp/backend/src/app.js`:

```javascript
app.use('/health', ...);           // unchanged
app.use(`${API_PREFIX}/auth`, authRoutes);  // pairing, public
app.use(apiKeyAuth);               // after public routes
app.use(`${API_PREFIX}/meals`, mealRoutes);
app.use(`${API_PREFIX}/foods`, foodRoutes);
```

**Env additions** (`backend/.env.example`):

```env
API_KEY_REQUIRED=true              # false in dev if needed
PAIRING_ENABLED=true
PAIRING_SECRET=<long-random>       # HMAC for pairing codes
ADMIN_BOOTSTRAP_KEY=               # optional single key from env for first run
```

### 1.6 Key issuance flows

| Method | When | How |
|--------|------|-----|
| **CLI script** | First deploy, dev | `node scripts/issueApiKey.js --label "My Phone"` → print secret once |
| **Pairing endpoint** | Mobile onboarding | User enters 6-digit code shown on server admin UI or terminal |
| **Env bootstrap** | Homelab | `ADMIN_BOOTSTRAP_KEY` in `.env` for initial access |

**Pairing flow (recommended for mobile):**

```mermaid
sequenceDiagram
  participant Admin as Server Admin
  participant API as Express API
  participant App as Flutter App

  Admin->>API: POST /api/v1/auth/pairing-codes (admin CLI)
  API-->>Admin: code 482913 (TTL 5 min)
  Admin->>App: User types code + base URL
  App->>API: POST /api/v1/auth/pair { code, deviceLabel }
  API-->>App: { apiKey, keyId } (once)
  App->>App: Store in flutter_secure_storage
  App->>API: GET /meals/summary/today + Authorization
  API-->>App: 200 + data
```

Pairing codes: short-lived rows in `pairing_codes` (code_hash, expires_at, used_at).

### 1.7 Rotation and revocation

| Action | Server | Mobile |
|--------|--------|--------|
| **Revoke** | Set `revoked_at` on key row | Next request → 401 → show re-pair screen |
| **Rotate** | Issue new key; grace period: old key valid 24h | On 401 with `code: KEY_ROTATED`, prompt import new key |
| **Multiple devices** | Multiple rows in `api_keys` | One key per install (simplest) |

CLI: `node scripts/revokeApiKey.js --id 3`

### 1.8 Mobile storage (Android)

| Data | Storage | Package |
|------|---------|---------|
| API key | Encrypted | `flutter_secure_storage` |
| Base URL | `SharedPreferences` | `shared_preferences` |
| Cached meals (optional) | Hive / drift | Phase 6 |

- Use **Android Keystore**-backed options (`encryptedSharedPreferences: true` on Android).
- **Do not** put keys in `--dart-define` for release builds (visible in APK analysis).
- Clear key on logout / “Disconnect server”.

### 1.9 Error responses (extend existing handler)

Align with `/home/digit1024/proj/dietapp/backend/src/middleware/errorHandler.js`:

| HTTP | `code` | `error` (example) |
|------|--------|-------------------|
| 401 | `UNAUTHORIZED` | Invalid or missing API key |
| 403 | `FORBIDDEN` | Insufficient scope |
| 429 | `RATE_LIMITED` | Too many requests (Phase 7) |

Example:

```json
{
  "success": false,
  "error": "Invalid or missing API key",
  "code": "UNAUTHORIZED"
}
```

### 1.10 Migration from open API

| Step | Action |
|------|--------|
| 1 | Ship middleware with `API_KEY_REQUIRED=false` default in dev |
| 2 | Add `issueApiKey` script; document in backend README |
| 3 | Update React frontend to send key via env `VITE_API_KEY` (optional) |
| 4 | Enable `API_KEY_REQUIRED=true` in production |
| 5 | Mobile always sends key from secure storage |

**No breaking change for local dev** if env flag stays off until keys are configured.

---

## 2) UX / UI — Android Flutter (Material 3)

### 2.1 Design system

- **Material 3** via `ThemeData(useMaterial3: true)` in `/home/digit1024/proj/dietapp/mobile/lib/core/theme/app_theme.dart` (to create).
- **Dynamic color:** optional `dynamic_color` package (Android 12+).
- **Typography:** `Theme.of(context).textTheme` — `headlineSmall` for screen titles, `titleMedium` for meal names.
- **Navigation:** `NavigationBar` (bottom) + nested `go_router` branches.

### 2.2 Information architecture

```mermaid
flowchart TB
  subgraph Onboarding
    A[Splash] --> B{Has API key?}
    B -->|No| C[Server URL + Pair]
    B -->|Yes| D[Main Shell]
    C --> D
  end

  subgraph Main["Bottom nav"]
    D --> T[Today]
    D --> L[Log]
    D --> W[Week]
    D --> S[Settings]
  end

  T --> T1[Daily summary]
  T --> T2[Meals by type]
  L --> L1[Food search]
  L --> L2[Portion + confirm]
  W --> W1[7-day chart]
  W --> W2[Macro averages]
  S --> S1[Goals]
  S --> S2[Server / key]
```

### 2.3 Primary screens

| Screen | Route | Purpose |
|--------|-------|---------|
| Splash | `/` | Load auth + theme |
| Pairing | `/onboarding` | Base URL, pairing code, test connection |
| Today | `/today` | Daily rings/cards, meal list by type |
| Log meal | `/log` | Search food → portion → save |
| Week | `/week` | 7-day calories + macro trend |
| Goals | `/settings/goals` | Calorie + macro targets |
| Settings | `/settings` | Server, disconnect, theme, about |

### 2.4 Key user flows (text wireframes)

**Onboarding**

```
┌─────────────────────────────┐
│  Connect to your server     │
│  ┌───────────────────────┐  │
│  │ https://192.168.1.10  │  │  Base URL
│  └───────────────────────┘  │
│  ┌───────────────────────┐  │
│  │ Pairing code: ______  │  │  6 digits
│  └───────────────────────┘  │
│  [ Test connection ]        │
│  [ Continue ]               │
└─────────────────────────────┘
```

**Daily log (Today)**

```
┌─────────────────────────────┐
│  Mon, Jun 1        [< >]    │
│  ╭─────╮  1,240 / 2,000 kcal│  Circular progress
│  │ 62% │  P 95  C 140  F 48 │
│  ╰─────╯                    │
│  ▼ Breakfast (320 kcal)      │  ExpansionTile per meal type
│     • Eggs + toast          │
│  ▼ Lunch (empty)            │
│  [ + Log food ]  FAB        │
└─────────────────────────────┘
```

**Food search → add**

```
Search "chicken" → list (FTS results)
  → tap item → detail (per 100g + portions)
  → pick portion (tbsp / g) + quantity slider
  → preview macros → Save → POST /meals
```

**Weekly progress**

```
Bar chart: Mon–Sun calories vs goal line
Summary row: avg calories, days on target
Tap day → navigate to Today with that date
```

### 2.5 Component inventory

| Component | Usage | Flutter widget / package |
|-----------|--------|---------------------------|
| Calorie ring | Today header | Custom `CustomPainter` or `percent_indicator` |
| Macro chips | P/C/F under ring | `FilterChip` / `Wrap` |
| Summary cards | Quick stats | `Card` + `ListTile` (mirror web `SummaryCards`) |
| Meal section | Group by type | `ExpansionTile` |
| Meal row | Name, kcal, swipe delete | `Dismissible` + `ListTile` |
| Food search field | Log flow | `SearchBar` (M3) |
| Food result tile | Search results | `ListTile` + subtitle macros |
| Portion picker | Quantity | `Slider` + `DropdownButton` (portions from API) |
| Week bar chart | Trends | `fl_chart` |
| Goal stepper | Settings | `TextFormField` + validation |
| Error banner | API failures | `MaterialBanner` |
| Loading | Network | `CircularProgressIndicator` / skeleton |

Reference web patterns: `/home/digit1024/proj/dietapp/frontend/src/components/summary/SummaryCards.jsx`, `charts/CaloriesChart.jsx`.

### 2.6 Accessibility and polish

- **Touch targets:** min 48×48 dp; FAB not overlapping system nav.
- **Semantics:** `Semantics(label: 'Calories 1240 of 2000')` on progress ring.
- **Contrast:** test light/dark with M3 `ColorScheme.fromSeed`.
- **Localization:** structure strings in `lib/l10n/app_en.arb` (English first).
- **Haptics:** light feedback on successful log (`HapticFeedback.lightImpact`).
- **Offline message:** when health check fails, show “Can’t reach server” with retry (Phase 6 expands).

---

## 3) Clean application architecture (Flutter)

### 3.1 Layering

```
presentation/   Widgets, routes, Riverpod consumers
domain/         Entities, use cases (optional thin layer)
data/           Repositories, DTOs, API client, local cache
core/           Theme, config, auth, DI, errors
```

**Dependency rule:** `presentation → domain → data` (domain does not import Flutter).

### 3.2 State management: **Riverpod 2.x**

| Choice | Rationale |
|--------|-----------|
| **Riverpod** | Compile-safe, testable, fits async repositories; already referenced in planned `auth_provider.dart` |
| Not Bloc | More boilerplate for CRUD-heavy app |
| Not Provider alone | Less ergonomic for async + family providers |

**Patterns:**

- `Provider<ApiClient>` — configured with base URL + key interceptor.
- `FutureProvider.family<DailySummary, Date>` — today view.
- `AsyncNotifier` for meal list mutations (add/delete).
- `StateNotifier` for pairing wizard steps.

### 3.3 Repository pattern

| Repository | API | Local (later) |
|------------|-----|----------------|
| `MealRepository` | `/api/v1/meals`, `/summary/:date` | Hive cache Phase 6 |
| `FoodRepository` | `/api/v1/foods/search`, `/:id` | — |
| `AuthRepository` | `/api/v1/auth/pair`, secure storage | — |
| `GoalsRepository` | local only initially | `shared_preferences` |

DTOs: `json_serializable` + `freezed` for immutable models.

### 3.4 API client

Use **`dio`** with interceptors:

```dart
// lib/core/api/api_client.dart
- BaseOptions(baseUrl, connectTimeout)
- Interceptor: inject Authorization: ApiKey …
- Interceptor: map DioException → AppException
- Parse { success, data, error, code }
```

Mirror contract from `/home/digit1024/proj/dietapp/frontend/src/services/api.js`.

### 3.5 Proposed folder structure

```
/home/digit1024/proj/dietapp/mobile/
├── pubspec.yaml
├── lib/
│   ├── main.dart
│   ├── app.dart
│   ├── router.dart
│   ├── core/
│   │   ├── api/
│   │   │   ├── api_client.dart
│   │   │   └── api_exception.dart
│   │   ├── auth/
│   │   │   ├── auth_storage.dart
│   │   │   └── auth_provider.dart
│   │   ├── config/env.dart
│   │   └── theme/app_theme.dart
│   ├── data/
│   │   ├── dto/
│   │   ├── repositories/
│   │   └── mappers/
│   ├── domain/
│   │   ├── models/
│   │   └── usecases/          # optional
│   └── features/
│       ├── onboarding/
│       ├── today/
│       ├── log_meal/
│       ├── trends/
│       └── settings/
├── test/
│   ├── unit/
│   └── widget/
└── android/                   # existing shell
```

### 3.6 Dependency injection

Riverpod providers **are** DI — no `get_it` unless you prefer it for non-widget entry points.

```dart
final apiClientProvider = Provider<ApiClient>((ref) {
  final storage = ref.watch(authStorageProvider);
  return ApiClient(baseUrl: ref.watch(baseUrlProvider), getKey: storage.readKey);
});
```

### 3.7 Error handling

| Layer | Handling |
|-------|----------|
| API | `ApiException.fromDio` with `code` |
| Repository | Catch → `Result<T>` or rethrow |
| UI | `AsyncValue.when(error: …)` + retry |

User-facing copy: network vs 401 (re-pair) vs validation.

### 3.8 Testing strategy

| Level | Focus | Tools |
|-------|--------|-------|
| Unit | Repositories, mappers, macro math | `flutter_test`, `mocktail` |
| Widget | Today screen states, pairing form | `flutter_test`, `ProviderScope` overrides |
| Integration | Optional: patrol / integration_test against local API | Phase 7 |

**CI:** `flutter analyze`, `flutter test` on PR.

### 3.9 Core dependencies (`pubspec.yaml` target)

```yaml
dependencies:
  flutter_riverpod: ^2.x
  go_router: ^14.x
  dio: ^5.x
  flutter_secure_storage: ^9.x
  shared_preferences: ^2.x
  freezed_annotation: ^2.x
  json_annotation: ^4.x
  fl_chart: ^0.69.x
  intl: ^0.19.x

dev_dependencies:
  build_runner: ^2.x
  freezed: ^2.x
  json_serializable: ^6.x
  mocktail: ^1.x
```

---

## 4) Implementation phases

Effort key: **S** ≈ 1–2 sessions · **M** ≈ 3–5 · **L** ≈ 1–2 weeks

### Phase 0 — Foundation (Mobile scaffold + dev ergonomics)

| | |
|--|--|
| **Goals** | Runnable Flutter Android app; project structure; theme; router shell |
| **Depends on** | Flutter SDK, Android SDK |
| **Effort** | **M** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 0.1 | `flutter create` under `/home/digit1024/proj/dietapp/mobile` (merge with existing `android/`) | Mobile |
| 0.2 | Add `pubspec.yaml` deps (Riverpod, go_router, dio, secure storage) | Mobile |
| 0.3 | Implement `app_theme.dart`, `router.dart`, empty shell + `NavigationBar` | Mobile |
| 0.4 | Placeholder screens: Today, Log, Week, Settings | Mobile |
| 0.5 | Document dev API URL (`10.0.2.2:5000` emulator, LAN IP for device) | Docs |
| 0.6 | `.gitignore` for `mobile/.dart_tool`, `build/` | Mobile |

**Acceptance criteria**

- [ ] `flutter run` on Android emulator shows 4-tab shell
- [ ] `flutter analyze` clean
- [ ] Material 3 theme applied

**Backend:** none

---

### Phase 1 — API key auth (backend + client wiring)

| | |
|--|--|
| **Goals** | Secure `/api/v1/*`; issue keys; mobile stores and sends key |
| **Depends on** | Phase 0 |
| **Effort** | **M** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 1.1 | Migration + `ApiKey` model + repository | Backend |
| 1.2 | `apiKeyAuth` middleware + env flag | Backend |
| 1.3 | `scripts/issueApiKey.js` + `revokeApiKey.js` | Backend |
| 1.4 | Tests: 401 without key, 200 with key | Backend |
| 1.5 | `AuthStorage` + dio interceptor | Mobile |
| 1.6 | Settings: paste API key + base URL (manual path before pairing UI) | Mobile |
| 1.7 | Swagger + README update | Backend |

**Acceptance criteria**

- [ ] `curl` without key → 401 when `API_KEY_REQUIRED=true`
- [ ] Mobile settings can save key; `GET /meals/summary/today` succeeds
- [ ] Key not visible in debug logs

**Backend:** **primary** · **Mobile:** storage + interceptor

---

### Phase 2 — Onboarding and pairing

| | |
|--|--|
| **Goals** | First-run UX; pairing code exchange |
| **Depends on** | Phase 1 |
| **Effort** | **M** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 2.1 | `pairing_codes` table + `POST /auth/pair` + CLI to generate code | Backend |
| 2.2 | `pairing_screen.dart` + connection test (`/health`) | Mobile |
| 2.3 | Redirect: no key → onboarding; has key → `/today` | Mobile |
| 2.4 | Settings: disconnect (clear secure storage) | Mobile |

**Acceptance criteria**

- [ ] Fresh install → pairing → lands on Today with data
- [ ] Invalid code shows error; expired code handled

---

### Phase 3 — Today (daily dashboard)

| | |
|--|--|
| **Goals** | Daily summary, meal list by type, date navigation |
| **Depends on** | Phase 2 |
| **Effort** | **M** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 3.1 | `MealRepository.getDailySummary(date)` | Mobile |
| 3.2 | `today_screen.dart`: ring + macro chips + sections | Mobile |
| 3.3 | Date picker / prev-next day | Mobile |
| 3.4 | Pull-to-refresh | Mobile |
| 3.5 | Swipe-to-delete meal → `DELETE /meals/:id` | Mobile |

**Acceptance criteria**

- [ ] Matches backend summary totals for a seeded day
- [ ] Empty day shows zeros, not crash
- [ ] Meal type grouping consistent with backend `MealService` logic

**API:** `GET /api/v1/meals/summary/:date` (existing)

---

### Phase 4 — Log meal (food search + CRUD)

| | |
|--|--|
| **Goals** | Search FDC foods, portion math, create meal |
| **Depends on** | Phase 3 |
| **Effort** | **L** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 4.1 | `FoodRepository` search + detail | Mobile |
| 4.2 | `log_meal_screen.dart`: debounced search | Mobile |
| 4.3 | Portion calculator (per 100g × gramWeight) | Mobile |
| 4.4 | `POST /api/v1/meals` with computed macros | Mobile |
| 4.5 | Optional: link `fdcId` on meal model | Backend (optional) |
| 4.6 | Food API tests in mobile unit tests (mocked) | Mobile |

**Acceptance criteria**

- [ ] Search “chicken” returns FTS results
- [ ] Saving meal updates Today without restart
- [ ] Validation errors from backend surfaced in UI

**API:** `/home/digit1024/proj/dietapp/backend/FOOD_API_DESIGN.md` endpoints

---

### Phase 5 — Goals and calorie target UI

| | |
|--|--|
| **Goals** | User-defined calorie/macro goals on Today + Week |
| **Depends on** | Phase 3 |
| **Effort** | **S** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 5.1 | Local `Goals` model in `shared_preferences` | Mobile |
| 5.2 | Goals screen in settings | Mobile |
| 5.3 | Today ring uses goal calories | Mobile |

**Acceptance criteria**

- [ ] Changing goal updates ring denominator immediately
- [ ] Goals survive app restart

**Backend:** none (optional future `user_settings` table)

---

### Phase 6 — Weekly progress (trends)

| | |
|--|--|
| **Goals** | 7-day chart and averages |
| **Depends on** | Phase 3, 5 |
| **Effort** | **M** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 6.1 | **Backend:** `GET /api/v1/meals/summary/weekly?end=YYYY-MM-DD&days=7` (single query) | Backend |
| 6.2 | `trends_screen.dart` + `fl_chart` bar chart | Mobile |
| 6.3 | Tap bar → navigate to Today with date | Mobile |
| 6.4 | Show “days on target” vs goal | Mobile |

**Acceptance criteria**

- [ ] Week view loads in one request (not 7 sequential)
- [ ] Chart matches sum of daily summaries

**Note:** Web today uses `/home/digit1024/proj/dietapp/frontend/src/hooks/useHistoricalCalories.js` (N parallel calls) — mobile should prefer aggregated endpoint.

---

### Phase 7 — Polish, HTTPS, and hardening

| | |
|--|--|
| **Goals** | Production-ready networking and UX |
| **Depends on** | Phases 1–6 |
| **Effort** | **M** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 7.1 | Document HTTPS setup (`backend/src/server.js` certs) | Docs |
| 7.2 | Certificate pinning (optional) or cleartext only in debug | Mobile |
| 7.3 | Rate limiting middleware (`express-rate-limit`) | Backend |
| 7.4 | Skeleton loaders, error retry, snackbars | Mobile |
| 7.5 | Widget + unit test coverage for critical paths | Mobile |

**Acceptance criteria**

- [ ] Release build talks to HTTPS server on LAN/VPN
- [ ] 401 shows re-pair flow, not generic crash

---

### Phase 8 — Offline cache (optional / stretch)

| | |
|--|--|
| **Goals** | Read-only today view when offline |
| **Depends on** | Phase 3–4 |
| **Effort** | **L** |

**Tasks**

| # | Task | Side |
|---|------|------|
| 8.1 | Hive/drift cache for meals + last summary | Mobile |
| 8.2 | Queue writes when offline (stretch) | Mobile |

---

### Phase dependency graph

```mermaid
flowchart LR
  P0[Phase 0 Scaffold] --> P1[Phase 1 API Keys]
  P1 --> P2[Phase 2 Pairing]
  P2 --> P3[Phase 3 Today]
  P3 --> P4[Phase 4 Log Meal]
  P3 --> P5[Phase 5 Goals]
  P3 --> P6[Phase 6 Week]
  P5 --> P6
  P4 --> P7[Phase 7 Polish]
  P6 --> P7
  P7 --> P8[Phase 8 Offline]
```

---

## 5) Backend API quick reference (mobile)

| Method | Path | Auth (planned) | Used in phase |
|--------|------|----------------|---------------|
| GET | `/health` | No | 2 |
| POST | `/api/v1/auth/pair` | No | 2 |
| GET | `/api/v1/meals?date=` | Key | 3 |
| GET | `/api/v1/meals/summary/:date` | Key | 3, 6 |
| POST | `/api/v1/meals` | Key | 4 |
| DELETE | `/api/v1/meals/:id` | Key | 3 |
| GET | `/api/v1/foods/search?q=` | Key | 4 |
| GET | `/api/v1/foods/:id` | Key | 4 |
| GET | `/api/v1/meals/summary/weekly` | Key | 6 (new) |

**Meal create body** (from Swagger in `mealRoutes.js`): `date`, `time`, `mealName`, `quantity`, `unit`, `calories`, optional `protein`, `carbs`, `fat`, `fiber`, `sugar`, `notes`.

---

## 6) Gaps and blockers (codebase audit)

| Gap | Impact | Recommendation |
|-----|--------|----------------|
| ~~No mobile source~~ | Resolved | `flutter create` + full `lib/` tree |
| **No API authentication** | Resolved | `API_KEY_REQUIRED` + `apiKeyAuth` middleware |
| ~~No weekly summary endpoint~~ | Resolved | `GET /api/v1/meals/summary/weekly` |
| **No user/goals on server** | Goals local-only OK for v1 | Phase 5 local storage |
| **No `mealType` column on Meal** | Type inferred from time server-side | Display grouped types from API response |
| **README still mentions in-memory DB** | Confusing | Backend uses SQLite at `~/diet.db` — doc drift only |
| **Rust backend** | N/A | Stack is **Node/Express**, not Rust — plan targets actual stack |

**Partial mobile artifacts:** `/home/digit1024/proj/dietapp/mobile/android/` exists (MainActivity, icons); build outputs under `mobile/build/` and `.dart_tool/` suggest a prior build, but **source was removed or never committed**.

---

## 7) Working with the agent (execution checklist)

When starting a phase with the agent, provide:

1. **Phase number** from section 4  
2. **Acceptance criteria** to verify  
3. **Backend URL** and whether `API_KEY_REQUIRED` is on  
4. **“Android only”** — no iOS targets  

Suggested first session: **Phase 0 + Phase 1** (scaffold + API keys).

---

## Appendix A — Meal type inference (backend behavior)

Meal type (breakfast/lunch/dinner/snack) is derived from `time` on create/update in `MealService` — mobile should send correct `time` and display the type returned in summary payloads. Confirm field names in API responses when implementing DTOs (`totalFat` vs `totalFats` — web converts in `/home/digit1024/proj/dietapp/frontend/src/hooks/useMeals.js`).

## Appendix B — Emulator networking

| Target | Base URL |
|--------|----------|
| Android emulator → host machine | `http://10.0.2.2:5000` |
| Physical device → dev PC | `http://<LAN-IP>:5000` |
| Production | `https://<your-domain>` |

---

*Document path: `/home/digit1024/proj/dietapp/Mobile_app.md`*
