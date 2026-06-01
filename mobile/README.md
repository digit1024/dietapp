# Diet Tracker — Android (Flutter)

Material 3 Android client for the Diet Tracker API.

## Prerequisites

- Flutter SDK 3.10+
- Running backend (see [root README](../README.md))
- USB debugging enabled for a physical device, or an Android emulator

## Run

```bash
cd mobile
flutter pub get
flutter devices
flutter run -d <device-id>
```

Release build on a connected device:

```bash
flutter run -d <device-id> --release
```

## Server URL

The app defaults to the **emulator** host. On a **physical device**, use your PC’s LAN address (same Wi‑Fi).

| Target | Base URL |
|--------|----------|
| Emulator → host | `http://10.0.2.2:5000` |
| Physical device → PC | `http://192.168.x.x:5000` |

Find LAN IP on Linux:

```bash
hostname -I | awk '{print $1}'
```

Start the backend so the phone can reach it:

```bash
cd ../backend
HOST=0.0.0.0 npm run dev
```

Cleartext HTTP is allowed in `AndroidManifest.xml` for local development.

## First-time setup in the app

1. Open the app → **Connect to server**
2. Enter base URL (see table above)
3. **Test connection** → should reach `GET /health`
4. Either:
   - **Pairing code** — on the server: `npm run auth:pairing-code` (requires `API_KEY_REQUIRED=true`), or
   - **API key** — on the server: `npm run auth:issue-key -- --label "Phone"` (paste key when auth is on)
5. If `API_KEY_REQUIRED=false`, tap **Continue** without a key (dev only)

## Screens

| Tab | Route | Function |
|-----|-------|----------|
| Today | `/today` | Daily ring, macros, meals by type, swipe delete |
| Log | `/log` | Food search, portion, save meal |
| Week | `/week` | 7-day calorie chart vs goal |
| Settings | `/settings` | Goals, reconnect, disconnect |

## Integration / E2E tests

Host-run tests (real API, no device required) — **recommended**:

```bash
cd ../backend && npm run dev   # http://127.0.0.1:5000
cd mobile
./scripts/run_e2e.sh host
# or:
flutter test test/e2e_integration_test.dart --dart-define=API_BASE_URL=http://127.0.0.1:5000
```

Coverage: empty day, day with meals, date navigation, weekly chart, swipe delete, edit meal, food search + log (skipped if food DB has no matches).

Device tests (`integration_test/`) need USB debugging and may hit VM-service flakes on some phones; use `adb reverse tcp:5000 tcp:5000` when the API runs on the host:

```bash
./scripts/run_e2e.sh device <device-id> http://127.0.0.1:5000
```

Test meals are prefixed with `E2E_` and cleaned up via the API helper after each test.

## Architecture

```
lib/
├── core/           # api_client, auth_storage, theme, config
├── data/           # repositories (meal, food, auth, goals)
├── domain/models/  # DTOs
├── features/       # screens + providers
├── router.dart     # go_router + auth redirect
└── main.dart
```

- **State:** Riverpod  
- **HTTP:** dio + `Authorization: ApiKey …` interceptor  
- **Secrets:** `flutter_secure_storage`  
- **Goals:** `shared_preferences` (local only)

## Debug logcat

```bash
adb logcat --pid=$(adb shell pidof com.dietapp.dietapp_mobile) -v brief
```

Release builds log little Dart output; use `flutter run` (debug) for verbose API errors.

## Tests

```bash
flutter analyze
flutter test
```
