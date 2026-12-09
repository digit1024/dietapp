# Diet Tracker — Flutter app (web + Android)

Material 3 client for the Diet Tracker FastAPI server. One codebase, two
targets: a web bundle the server serves itself, and an Android APK.

## Prerequisites

- Flutter 3.47.8 / Dart 3.13.7 (`stable`) — see [`docs/STACK.md`](../docs/STACK.md) §8
- A running server: `cd ../server && uvicorn app.main:app --reload --port 8000`
- For Android: a device with USB debugging, or an emulator

## Run

```bash
cd app
flutter pub get
flutter devices
flutter run -d chrome              # web, same origin as the server that serves it
flutter run -d <android-device-id> # Android
```

Release builds:

```bash
flutter build web --release        # → build/web, copied into server/static by scripts/build_app.sh
flutter build apk --release
```

## Server URL

| Target | Base URL | Notes |
|--------|----------|-------|
| Web | *(same origin)* | The bundle is served **by** the API, so there is nothing to configure |
| Android emulator → host | `http://10.0.2.2:8000` | The default for native builds |
| Physical device → PC | `http://<lan-ip>:8000` | Set it on the login screen or in Settings |

Override the native default at build time:

```bash
flutter build apk --dart-define=DIET_SERVER=http://192.168.1.20:8000
```

The value is persisted under `dietapp.server` and can be changed at runtime in
**Settings → Server URL**. Cleartext HTTP is allowed in `AndroidManifest.xml`
for local development only — a production build must serve HTTPS and drop
`android:usesCleartextTraffic`.

## Signing in

There is exactly one user, taken from the server's `ADMIN_USER` /
`ADMIN_PASSWORD` (see `../.env.example`). `POST /api/v1/login` returns a JWT
which the app stores in `shared_preferences` (`dietapp.token`) and sends as
`Authorization: Bearer …`. A `401` from any call clears the token and returns
you to the login screen.

The login screen also has a **Test connection** action (`GET /healthz`) for
checking a self-hosted origin before signing in.

## Screens

| Tab | Route | Function |
|-----|-------|----------|
| Today | `/today` | Calorie ring, macro totals, meals grouped by type, swipe to delete, tap to edit |
| Log | `/log` | Food search (debounced, portion + quantity) **or** manual entry |
| Week | `/week` | 7-day calorie chart against the goal, averages, tap a bar to open that day |
| Settings | `/settings` | Account, server URL, test connection, goals, about |

`/today?date=YYYY-MM-DD` opens a specific day (used by the Week drill-down) and
`/goals` is the targets editor.

## Layout

```
lib/
├── main.dart              # → bootstrapApp()
├── bootstrap.dart         # ProviderScope + overrides seeded from storage
├── app.dart               # MaterialApp.router
├── router.dart            # GoRouter + auth redirect
├── config.dart            # AppConfig: name, default server, pref keys
├── theme.dart             # colour/text tokens + themeData(brightness:)
├── shell.dart             # responsive NavigationRail / NavigationBar + FAB
├── core/                  # api/, auth/, config/, utils/ — no UI
├── data/repositories/     # the only place HTTP is called
├── domain/models/         # immutable DTOs, hand-written fromJson (dart: only)
├── features/              # login, today, log_meal, trends, settings
└── widgets/               # components shared by two or more features
```

Dependency direction is one-way: `features/` → providers → `data/repositories/`
→ `core/api`. Widgets never touch Dio. See `docs/STACK.md` §3.

State is Riverpod 3: `Notifier` + `NotifierProvider` (there is no `StateProvider`
any more), `FutureProvider.autoDispose[.family]` for reads, and
`ref.invalidate(…)` rather than `ref.refresh(…)` so a refetch keeps the previous
values on screen instead of flashing a spinner.

## Tests

```bash
flutter analyze
dart format --output=none --set-exit-if-changed .
flutter test --exclude-tags e2e     # unit + widget, hermetic
```

E2E suites are tagged `e2e` and skipped by default (`dart_test.yaml`). They
drive a real server and log in for a bearer token:

```bash
cd ../server && SQLITE_PATH=/tmp/e2e.db ADMIN_PASSWORD=testpass \
  uvicorn app.main:app --port 8000 &
cd ../app
E2E_PASSWORD=testpass ./scripts/run_e2e.sh host              # on the VM
E2E_PASSWORD=testpass ./scripts/run_e2e.sh device <id> http://127.0.0.1:8000
```

Seeded meals are named with the `E2E_` prefix and deleted in `tearDown`
(including the ones the UI created). The food-search test skips itself when the
server's food table is empty — populate it with `../scripts/import_foods.py`.
