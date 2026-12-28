# Diet Tracker — Flutter app (web + Android)

Material 3 client for the Diet Tracker FastAPI server. One codebase, two
targets: a web bundle the server serves itself, and an Android APK.

## Prerequisites

- Flutter 3.50.3 / Dart 3.14.3 (`stable`) — see [`docs/STACK.md`](../docs/STACK.md) §8
- A running server against PostgreSQL 17. Easiest: from the repo root,
  `python3 scripts/gen_env.py && docker compose up -d --build` (serves the API on
  port 8000). For a host-run server, `docker compose up -d db` and point
  `DATABASE_URL` at `postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp`.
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

**P3b APK-build status (2026-12-17):** the Android build could NOT run —
verified on this host: Flutter 3.50.3 is installed (`~/.local/opt/flutter`),
but `flutter doctor -v` reports `[✗] Android toolchain — Unable to locate
Android SDK` (`ANDROID_HOME`/`ANDROID_SDK_ROOT` unset, no `~/Android`), and
there is **no JDK at all** (`java`/`javac` absent, `/usr/lib/jvm` missing,
`update-alternatives --list java` empty; `sdkmanager`/`adb` absent). Missing
for a build: Android SDK (platform + build-tools), JDK 17, SDK licenses.
Until the first build passes, the P3a **N8 manifest changes**
(`android/app/src/main/AndroidManifest.xml`: the url_launcher `<queries>`
intent visibility block) are only text/review-verified, NOT compile-verified.
Exact commands once the hardware is provisioned:

```bash
# one-time: install Flutter stable + Android SDK + JDK 17, then
flutter doctor -v                              # "Android toolchain" must be ✓
flutter config --android-sdk "$HOME/Android/Sdk"
yes | sdkmanager --licenses                    # unaccepted licenses fail gradle
cd app
flutter pub get
flutter build apk --debug                      # first pass: proves N8 compiles
flutter build apk --release                    # release signing = android key.properties
```

## Server URL

| Target | Base URL | Notes |
|--------|----------|-------|
| Web | *(same origin)* | The bundle is served **by** the API, so there is nothing to configure |
| Android emulator → host | `http://10.0.2.2:8000` | The default for native builds |
| Physical device → PC | `http://<lan-ip>:8000` | Set it on the login screen or in Settings |

Override the native default at build time:

```bash
flutter build apk --debug --dart-define=DIET_SERVER=http://192.168.1.20:8000
```

The value is persisted under `dietapp.server` and can be changed at runtime in
**Settings → Server URL**. Plain HTTP works in debug and profile builds only. A
**release** build refuses any server that is not `https://`, including a stored
one: cleartext is off in the main manifest, and because Dart sockets ignore that
flag, `lib/core/config/server_url_policy.dart` checks every request too.

## Google Play build

```bash
DIET_SERVER=https://<public-server> PRIVACY_URL=https://<policy-page> \
  ../scripts/build_play.sh                    # signed AAB; uploads nothing
../scripts/build_play.sh --unsigned-check     # verify the build without the upload key
```

The signed build needs `android/key.properties` (gitignored; template:
`android/key.properties.example`). Without it, release builds fall back to the
debug key so `flutter run --release` works, and the script refuses the result.
`PRIVACY_URL` also works with a plain `flutter build web --dart-define=…`; when it
is empty the privacy link is hidden. Icons and store images come from
`../scripts/render_icons.py`, listing drafts are in `../store/listing.md`, and the
public pages in `../docs/legal/`.

## Signing in

The server is **multi-user** (since B2). `POST /api/v1/login` authenticates a
username/password against the database and returns a JWT with the account
object. The app stores the token in `shared_preferences` (`dietapp.token`) and
sends it as `Authorization: Bearer …`; a `401` from any call clears the token
and returns you to the login screen.

`ADMIN_USER` / `ADMIN_PASSWORD` are only the **bootstrap** for the first admin
account, seeded at startup — not a single shared user. Additional accounts are
created and approved by an admin (the `/api/v1/admin/*` API or
`../scripts/manage_users.py`), and every user sees only their own data. Change
the bootstrap password after the first login. See `../docs/DEPLOY.md` §6.

The login screen also has a **Test connection** action (`GET /healthz`) for
checking a self-hosted origin before signing in.

## Screens

| Tab | Route | Function |
|-----|-------|----------|
| Today | `/today` | Calorie ring, macro totals, meals grouped by type, swipe to delete, tap to edit |
| Log | `/log` | Food search (debounced 400 ms, min 3 letters — server trigram contract; inline hint below), portion + quantity, barcode **scan** (Android camera / web keyboard entry) **or** manual entry |
| Week | `/week` | 7-day calorie chart against the goal, averages, tap a bar to open that day |
| Settings | `/settings` | Account, server URL, test connection, goals, API tokens, about |

`/today?date=YYYY-MM-DD` opens a specific day (used by the Week drill-down),
`/goals` is the targets editor, and `/scan` runs the barcode journey — a hit
pushes `/scan/review` (product review), a miss pushes `/scan/manual` (manual
prefill). Android scans with the camera (with a keyboard-entry fallback that
permission denial routes into automatically); web is keyboard-only by design.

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

CI-vs-local analyze nuance (P5): CI runs the PINNED SDK and `flutter analyze`
exits 0. A NEWER local toolchain (≥3.47-0.0.pre, like the dev box used for the
OFF program) additionally reports ~77 `deprecated_member_use` INFOS purely
because it deprecates the `package:flutter/material.dart` re-export itself —
plain `flutter analyze` then exits 1 on version artifacts alone. The real gate
is `flutter analyze --no-fatal-infos` (must exit 0; docs/STACK.md §9) and it
must stay clean of any NON-deprecation issue: the last real lint
(`prefer_initializing_formals` in `scan_provider.dart`) was fixed at P5 —
verify the residue is ONLY `deprecated_member_use` before blaming the
toolchain.

E2E suites are tagged `e2e` and skipped by default (`dart_test.yaml`). They
drive a real, Postgres-backed server and log in for a bearer token:

```bash
# From the repo root, with a generated .env (python3 scripts/gen_env.py):
docker compose up -d db
cd server
DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp \
  ../.venv/bin/uvicorn app.main:app --port 8000 &
cd ../app
# Credentials default to the bootstrap admin (dev-admin-password unless .env
# overrides ADMIN_PASSWORD); pass a different account with E2E_USERNAME if you
# created one:
E2E_USERNAME=admin E2E_PASSWORD=dev-admin-password ./scripts/run_e2e.sh host
E2E_USERNAME=admin E2E_PASSWORD=dev-admin-password \
  ./scripts/run_e2e.sh device <id> http://127.0.0.1:8000
```

`run_e2e.sh host` runs BOTH tagged suites (`test/e2e_integration_test.dart`
and the P3 `test/e2e_scan_test.dart` scan ladder). The scan suite probes a REAL
OFF barcode, so the server should point at the OFF-seeded pipeline database:

```bash
# server against dietapp_off_dev (loaded + migrated to head by scripts/off/05_load.sh)
cd server && DATABASE_URL=postgresql://dietapp:<POSTGRES_PASSWORD>@localhost:5433/dietapp_off_dev \
  ../.venv/bin/uvicorn app.main:app --port 8000
```

RELEASE CHECKLIST (P3b): **the e2e scan suite must run on a device before
market launch — CI never runs it.** The standard gates exclude the `e2e` tag;
the device run (`run_e2e.sh device`, camera journey included) is a manual
release step.

Seeded meals are named with the `E2E_` prefix and deleted in `tearDown`
(including the ones the UI created). The food-search test skips itself when the
server's food table is empty — populate it with `../scripts/import_foods.py`.
