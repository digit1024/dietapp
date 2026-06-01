# Diet Tracker — Android (Flutter)

## Dev setup

1. Start the backend: `cd ../backend && npm run dev`
2. Issue an API key (when `API_KEY_REQUIRED=true`):
   ```bash
   npm run auth:pairing-code   # 6-digit code for mobile pairing
   # or
   npm run auth:issue-key -- --label "Emulator"
   ```
3. Run the app:
   ```bash
   flutter pub get
   flutter run
   ```

## API base URL

| Target | URL |
|--------|-----|
| Android emulator → host | `http://10.0.2.2:5000` |
| Physical device → PC | `http://<LAN-IP>:5000` |

Cleartext HTTP is enabled for debug builds (`AndroidManifest.xml`).

## Architecture

- `lib/core/` — API client, auth, theme
- `lib/data/repositories/` — HTTP + local goals
- `lib/domain/models/` — DTOs
- `lib/features/` — screens (Today, Log, Week, Settings, Onboarding)

State: **Riverpod**. Navigation: **go_router** with bottom nav shell.
