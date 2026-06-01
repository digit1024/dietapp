# Backend API — Diet Tracker

Express.js REST API with Sequelize, **SQLite** (`~/diet.db`), meal tracking, Food Data Central–style search (FTS5), and optional API key authentication.

## Quick start

```bash
npm install
cp .env.example .env   # optional
npm run dev            # http://0.0.0.0:5000 by default with HOST
```

Swagger: [http://localhost:5000/api-docs](http://localhost:5000/api-docs)

## Architecture

```
src/
├── config/          # constants, database, swagger
├── controllers/     # meal, food, auth
├── models/          # Meal, Food, ApiKey, PairingCode
├── repositories/    # data access
├── services/        # business logic
├── routes/          # mealRoutes, foodRoutes, authRoutes
├── middleware/      # apiKeyAuth, errorHandler, logger
├── utils/           # validators, apiKeyCrypto, pagination
├── app.js
└── server.js
```

## Database

- **SQLite** at `~/diet.db` (or `:memory:` when `NODE_ENV=test`)
- Tables: `diet_diary` (meals), `foods`, `foods_fts`, `api_keys`, `pairing_codes`
- Development: `sequelize.sync()` on startup

Food migration and import:

```bash
npm run migrate:foods
npm run import:foods
```

Docs: [`DATABASE_SCHEMA.md`](DATABASE_SCHEMA.md), [`FOOD_API_DESIGN.md`](FOOD_API_DESIGN.md)

## API routes

| Method | Path | Notes |
|--------|------|--------|
| GET | `/health` | No auth |
| POST | `/api/v1/auth/pair` | Exchange 6-digit code for API key |
| GET/POST/PUT/DELETE | `/api/v1/meals` | Protected when `API_KEY_REQUIRED=true` |
| GET | `/api/v1/meals/summary/:date` | Daily totals + meals |
| GET | `/api/v1/meals/summary/weekly` | Query: `end`, `days` |
| GET | `/api/v1/foods/search` | Query: `q`, pagination, calorie filters |
| GET | `/api/v1/foods/:id` | Food detail + portions |

## Authentication

**Default: open API** (`API_KEY_REQUIRED=false`).

When `API_KEY_REQUIRED=true`:

- Header: `Authorization: ApiKey dk_…` or `X-API-Key: dk_…`
- Invalid/missing key → `401` with `{ "code": "UNAUTHORIZED" }`
- Keys stored as SHA-256 hash; prefix `dk_` for lookup

CLI:

```bash
npm run auth:issue-key -- --label "Device name"
npm run auth:revoke-key -- --id 1
npm run auth:pairing-code          # 5-minute 6-digit code for mobile
```

Optional: `ADMIN_BOOTSTRAP_KEY` in `.env` (full secret, not in DB).

## Environment variables

See [`.env.example`](.env.example):

```env
PORT=5000
NODE_ENV=development
HOST=0.0.0.0

API_KEY_REQUIRED=false
PAIRING_ENABLED=true

# HTTPS_ENABLED=true
# ADMIN_BOOTSTRAP_KEY=dk_...
```

## Security features

| Feature | Status |
|---------|--------|
| Helmet | On |
| CORS | On |
| Input validation | Meal + food query params |
| API keys | Opt-in via env |
| Rate limiting | `express-rate-limit` on `/api/v1` |
| HTTPS | Opt-in via `HTTPS_ENABLED` + `certs/` |

## Testing

```bash
npm test
npm run test:coverage
npm run test:watch
```

Uses in-memory SQLite (`NODE_ENV=test`).

## Production

```bash
NODE_ENV=production API_KEY_REQUIRED=true npm run start:prod
```

Serves built frontend from `frontend/dist` when `NODE_ENV=production`.

## Scripts

| Script | Description |
|--------|-------------|
| `npm run dev` | Nodemon |
| `npm start` | Node |
| `npm run migrate:foods` | Create foods + FTS tables |
| `npm run import:foods` | Import FDC data |
| `npm run auth:issue-key` | Create API key |
| `npm run auth:revoke-key` | Revoke by id |
| `npm run auth:pairing-code` | Generate pairing code |

## Response format

Success:

```json
{ "success": true, "data": { } }
```

Error:

```json
{ "success": false, "error": "message", "code": "OPTIONAL" }
```

---

MIT · See [root README](../README.md) for full project setup.
