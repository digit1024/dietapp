# Diet Tracker

**Your calories, macros, and meals — on the web and on Android.**

A self-hosted diet tracker with a **Node.js + SQLite** API, a **React** dashboard, and a **Flutter** mobile app. Log meals in seconds, search a Food Data Central–style database, and see whether you’re on target for the day or the week.

<p align="center">
  <img src="screenshot/Screenshot_20260601_200721.jpg" alt="Today screen — calorie ring, macros, meals by type" width="320" />
</p>

<p align="center">
  <em>Material 3 dark theme · daily goal ring · protein / carbs / fat · meals grouped by Breakfast, Snack, and more</em>
</p>

---

## Screenshots

| Today | Log meal | Week |
|:---:|:---:|:---:|
| <img src="screenshot/Screenshot_20260601_200721.jpg" width="240" alt="Today — daily summary and meal list" /> | <img src="screenshot/Screenshot_20260601_200708.jpg" width="240" alt="Log meal — food search" /> | <img src="screenshot/Screenshot_20260601_200740.jpg" width="240" alt="Week — 7-day calorie chart vs goal" /> |
| Daily ring, macros, swipe-friendly meal list | FTS food search with kcal per 100g | Bar chart vs 2000 kcal goal · green on target · pink over |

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
| **Self-hosted** | Your data lives in `~/diet.db` on your machine — no third-party diet SaaS |
| **One API, two clients** | Same REST backend powers the React web app and the Android app |
| **Fast food lookup** | SQLite FTS5 search over imported FDC-style foods |
| **Sensible auth** | Dev-friendly open API locally; flip `API_KEY_REQUIRED` + pairing before Wi‑Fi exposure |
| **Built for real use** | Meal types from time, weekly summary in one request, E2E tests on mobile |

---

## Stack

| Layer | Tech | Docs |
|-------|------|------|
| API | Express, Sequelize, SQLite, Swagger | [`backend/README.md`](backend/README.md) |
| Web | React 19, Vite, Fluent-inspired UI | [`frontend/README.md`](frontend/README.md) |
| Mobile | Flutter 3, Riverpod, go_router, Material 3 | [`mobile/README.md`](mobile/README.md) |

```mermaid
flowchart LR
  subgraph clients
    Web[React Web]
    App[Flutter Android]
  end
  API[Express API\n/api/v1]
  DB[(SQLite\ndiet.db)]
  Web --> API
  App --> API
  API --> DB
```

---

## Features

### Tracking
- Daily summary — calories, protein, carbs, fat
- Meals CRUD with meal type inferred from time of day
- Date navigation and historical days
- Weekly chart vs calorie goal (single `GET` for 7 days)

### Food database
- Full-text search (`GET /foods/search?q=`)
- Food detail with portions and per-100g macros
- Import pipeline for FDC-style data — see [`backend/FOOD_IMPLEMENTATION_GUIDE.md`](backend/FOOD_IMPLEMENTATION_GUIDE.md)

### Mobile app
- **Today** — progress ring, macro chips, grouped meals, edit & swipe delete
- **Log** — search, pick portion, save
- **Week** — bar chart with on-target coloring
- **Settings** — goals, server URL, pairing / API key
- Secrets in **Android Keystore** via `flutter_secure_storage`

### API & ops
- OpenAPI / Swagger UI at `/api-docs`
- Optional API keys + 6-digit pairing for phones
- Rate limiting on `/api/v1`
- Optional HTTPS

---

## Quick start

### Prerequisites

- **Node.js** 18+ and **npm**
- **Flutter** 3.x + **Android SDK** (mobile only)

### Web (backend + frontend)

```bash
# Terminal 1 — API
cd backend
cp .env.example .env    # optional; sensible defaults for local dev
npm install
npm run dev             # http://localhost:5000

# Terminal 2 — UI
cd frontend
npm install
npm run dev             # http://localhost:3000
```

SQLite database: `~/diet.db` (models sync on startup in development).

**Optional — populate food search:**

```bash
cd backend
npm run migrate:foods
npm run import:foods
```

### Android

```bash
# Backend reachable from phone/emulator
cd backend
HOST=0.0.0.0 npm run dev

# App
cd mobile
flutter pub get
flutter run -d <device-id>
```

| Device | Server URL in app |
|--------|-------------------|
| Emulator → host PC | `http://10.0.2.2:5000` |
| Physical phone (same Wi‑Fi) | `http://<your-LAN-IP>:5000` |

Find LAN IP: `hostname -I | awk '{print $1}'`

Full mobile setup, E2E tests, and architecture: [`mobile/README.md`](mobile/README.md)

---

## Security

> **The API is open by default.** Treat `API_KEY_REQUIRED=false` as *development only*.

| Setting | Default | Meaning |
|---------|---------|---------|
| `API_KEY_REQUIRED` | `false` | Meals & foods work without a key |
| `HTTPS_ENABLED` | off | HTTP unless you add certs |
| Rate limit | on | ~300 req / 15 min per IP on `/api/v1` |

Always public: `GET /health`, `POST /api/v1/auth/pair` (when pairing enabled).

**Before exposing on Wi‑Fi or the internet:**

```bash
cd backend
# Set API_KEY_REQUIRED=true in .env
npm run dev
npm run auth:pairing-code              # 6-digit code for the app
# or
npm run auth:issue-key -- --label "My Phone"
```

```http
Authorization: ApiKey dk_your_secret_here
```

**Web UI:** The React frontend stores your API key encrypted in `localStorage` (PBKDF2 + AES-GCM). You choose a password to encrypt it; the password is never stored. While a tab is open, the decrypted key lives in `sessionStorage` until you close the tab or click **Lock**. See [`frontend/README.md`](frontend/README.md#api-key-authentication).

---

## API cheat sheet

Base: `http://localhost:5000/api/v1` · Interactive docs: [localhost:5000/api-docs](http://localhost:5000/api-docs)

| Method | Path | Auth when keys on |
|--------|------|-------------------|
| GET | `/health` | No |
| POST | `/auth/pair` | No |
| CRUD | `/meals`, `/meals/:id` | Yes |
| GET | `/meals/summary/:date` | Yes |
| GET | `/meals/summary/weekly?end=YYYY-MM-DD&days=7` | Yes |
| GET | `/foods/search?q=` | Yes |
| GET | `/foods/:id` | Yes |

**Example — create a meal:**

```bash
curl -X POST http://localhost:5000/api/v1/meals \
  -H "Content-Type: application/json" \
  -d '{
    "date": "2024-01-15",
    "time": "12:30",
    "mealName": "Chicken salad",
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
├── backend/          # Express API, SQLite, auth, food FTS
├── frontend/         # React web dashboard
├── mobile/           # Flutter Android app
├── screenshot/       # App screenshots (see gallery above)
├── CONTRIBUTING.md   # Code quality rules, conventions, and quality gates
├── Mobile_app.md     # Mobile development plan
└── README.md
```

---

## Testing

```bash
# Backend
cd backend && npm test

# Frontend
cd frontend && npm test

# Mobile
cd mobile && flutter analyze && flutter test

# Mobile E2E (API on host)
cd backend && npm run dev
cd mobile && ./scripts/run_e2e.sh host
```

Coding rules, conventions, and the full set of quality gates are in
[`CONTRIBUTING.md`](CONTRIBUTING.md).

---

## Production

```bash
cd backend
NODE_ENV=production API_KEY_REQUIRED=true npm run start:prod
```

Serves the built React app from `frontend/dist` on the same Express process.

---

## Environment (backend)

See [`backend/.env.example`](backend/.env.example):

```env
PORT=5000
NODE_ENV=development
HOST=0.0.0.0

API_KEY_REQUIRED=false
PAIRING_ENABLED=true
```

---

## License

MIT
