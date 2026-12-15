# Registration and approval implementation plan

> **Status:** Planned. Team/agent setup is implemented. Flutter and server
> registration implementation are **not** yet done.
>
> **Date:** 2026-12-15
>
> Companion to [BRAND_AND_GRAPHIC_GUIDELINES.md](../BRAND_AND_GRAPHIC_GUIDELINES.md),
> [REGISTRATION_FLOWS.md](../REGISTRATION_FLOWS.md),
> [REGISTRATION.md](../REGISTRATION.md), and
> [ONBOARDING.md](../ONBOARDING.md).

---

## 1. Objective

Ship a polished registration experience with clear approval states and an admin
control that can enable or disable self-registration at runtime.

The implementation must:

1. Let users register from the login screen.
2. Reuse the onboarding visual system with new registration-specific artwork.
3. Show a clear “admin disabled registration” state when registration is off.
4. Distinguish “registration request received” from “login credentials accepted but
   account is pending approval.”
5. Remember the last valid username; never default to `admin`.
6. Give the admin a separate registration control outside the existing admin tabs.
7. Keep email confirmation and captcha out of scope.

---

## 2. Product decisions

| Area | Decision |
|---|---|
| Login entry | “Create account” is always visible on the login screen. |
| Availability check | Client checks registration status before showing the form. |
| Disabled registration | Show explicit copy that an administrator disabled self-registration. |
| Status failure | Show connection/server error, not “admin disabled it.” |
| Pending screen | Title: **Approval pending**; meaning: registration approval pending. |
| Login pending feedback | If password is correct but account is pending, say explicitly that credentials are correct. |
| Email | Do not imply email confirmation or delivery. |
| Username memory | Remember last valid username per server URL. |
| Username persistence | Survives sign-out and app restart; never remember failed-login usernames. |
| Admin placement | Separate card on the Administration screen, not a fourth tab. |
| Admin confirmation | Enable and disable both require confirmation. |
| Runtime flag | Admin override persists across restart; env value is startup default. |
| Audit | Every admin toggle writes an audit entry. |
| Captcha | Out of scope. |
| Email confirmation | Out of scope. |

---

## 3. Final user journey

```mermaid
flowchart TD
    L[Login screen] --> S[Sign in]
    L --> C[Create account]
    C --> STATUS[GET registration status]

    STATUS -- enabled --> FORM[Registration form]
    STATUS -- disabled --> DISABLED[Admin disabled registration]
    STATUS -- failed --> NETWORK[Cannot check availability]

    FORM --> SUBMIT[POST register]
    SUBMIT -- 201 pending --> PENDING[Approval pending]
    SUBMIT -- conflict/validation/rate-limit --> FORM
    SUBMIT -- disabled race --> DISABLED

    S --> LOGIN[POST login]
    LOGIN -- 200 token --> TODAY[Go to Today / onboarding gate]
    LOGIN -- 401 --> BAD[Invalid username or password]
    LOGIN -- 403 account_pending --> PENDING_LOGIN[Approval pending<br/>credentials accepted]
    LOGIN -- 403 account_suspended --> SUSPENDED[Suspended message]

    PENDING --> L
    PENDING_LOGIN --> L
    DISABLED --> L
    DISABLED --> FORM
    NETWORK --> FORM
```

---

## 4. State machine

```mermaid
stateDiagram-v2
    [*] --> Login

    Login --> RegistrationChecking: Create account
    RegistrationChecking --> RegistrationForm: enabled
    RegistrationChecking --> RegistrationDisabled: disabled
    RegistrationChecking --> RegistrationUnavailable: network/status error

    RegistrationUnavailable --> RegistrationChecking: Retry
    RegistrationDisabled --> Login: Back to sign in
    RegistrationForm --> RegistrationPending: submit success
    RegistrationForm --> RegistrationForm: validation/error
    RegistrationForm --> RegistrationDisabled: admin disabled during form

    RegistrationPending --> Login: Back to sign in

    Login --> Active: login success
    Login --> RegistrationPending: account_pending after correct password
    Login --> Login: invalid credentials
    Login --> Login: account_suspended
    Active --> [*]: sign out
```

---

## 5. Required server changes

### 5.1 Runtime flag persistence

Add migration `server/alembic/versions/0006_runtime_flags.py`.

Create a table such as:

| Column | Purpose |
|---|---|
| `key` | Runtime flag name, e.g. `registration_enabled`. |
| `value` | Boolean override. |
| `updated_at` | Last changed timestamp. |
| `updated_by_user_id` | Admin user who changed it, nullable. |

Behaviour:

- Seed `registration_enabled` from `Settings.registration_enabled` only if absent.
- Existing override wins after restart.
- Admin toggle writes a new row and updates in-memory state in one transaction.
- For v1, assume single-process deployment. Multi-worker needs a shared invalidation
  strategy and should be documented as a follow-up if needed.

### 5.2 Shared runtime flag module

Add `server/app/runtime_flags.py`.

Responsibilities:

- Resolve `registration_enabled`.
- Load persisted flags after pool init.
- Set persisted flags from admin routes.
- Record audit rows through existing audit helpers.
- Keep the public status route, admin route, and register route using the same
  resolver.

Layering:

- It may import `db`, `config`, `users`, `psycopg`, and stdlib.
- It must not import FastAPI or know about `Request`/`Response`.

### 5.3 Public status endpoint

Add:

```text
GET /api/v1/registration/status
```

Response:

```json
{
  "enabled": true
}
```

Rules:

- Public, unauthenticated.
- Always exists, independent of registration enabled/disabled.
- `Cache-Control: no-store`.
- Reveals only whether registration is available.
- Does not reveal who changed it or why.
- Reflects the runtime override immediately.

### 5.4 Registration route behaviour

Keep `POST /api/v1/register` flag-gated.

When disabled:

- Preserve today’s conservative behaviour: it should still answer like an unknown
  path.
- Do not make the disabled register route itself return a distinguishable error.

The client should rely on `GET /api/v1/registration/status` for “admin disabled it.”
If submit returns disabled/unknown after status said enabled, show the disabled
race screen.

### 5.5 Admin endpoints

Add under `/api/v1/admin`, protected by existing admin dependency:

```text
GET  /api/v1/admin/registration
POST /api/v1/admin/registration
```

POST body:

```json
{
  "enabled": false
}
```

Rules:

- Returns resolved current state.
- Persists override.
- Writes audit entry.
- Updates in-memory state only after DB success.
- Public status follows the same resolved value.

Update the pinned admin route allowlist in `server/tests/test_tenancy.py`.

### 5.6 Audit actions

Extend audit actions with:

```text
registration.enable
registration.disable
```

Audit rows:

- `target_user_id = NULL`;
- actor is the admin user;
- detail may contain `{"enabled": true|false}`;
- no user data included.

---

## 6. Client core changes

### 6.1 Remembered username storage

Add support in:

- `app/lib/config.dart`
- `app/lib/core/auth/auth_storage_base.dart`
- `app/lib/core/auth/auth_storage.dart`
- `app/lib/core/auth/memory_auth_storage.dart`

Shape:

- Key: normalized server URL.
- Value: last valid username.

Rules:

- Remember after successful login.
- Remember after successful registration.
- Remember after correct-password login returns `account_pending`.
- Do not remember after wrong password, unknown user, network error, or validation
  error.
- Remembered username survives sign-out and app restart.
- `clearAll()` clears remembered usernames.
- `signOut()` clears current session/token state but does not clear remembered
  usernames.
- Changing server URL re-resolves the remembered username for that server.

### 6.2 Auth state

Extend auth state with a separate `rememberedUsername`.

Keep:

- `username`: current signed-in identity.
- `rememberedUsername`: login prefill from prior valid use.

Do not conflate them.

### 6.3 Auth repository

Add to `app/lib/data/repositories/auth_repository.dart`:

```dart
Future<bool> registrationStatus(String baseUrl)
Future<RegistrationResult> register({
  required String baseUrl,
  required String username,
  required String password,
  String? email,
})
```

Rules:

- Use `buildDio(baseUrl)`.
- Use `ApiException.fromDioException`.
- Registration does not send an auth token.
- Registration success returns account status, expected `pending`.
- No token is stored after registration.

### 6.4 Login result handling

Change login controller from boolean success to a result:

| Result | Trigger | Client behaviour |
|---|---|---|
| `signedIn` | `200` token | Store token, remember username, navigate to `/today`. |
| `pending` | `403 account_pending` | Remember username, navigate to pending screen with login copy. |
| `failed` | other errors | Show error; do not navigate to pending. |

Do not route based on message text. Use stable error code.

---

## 7. Registration UI

### 7.1 Routes

Add public routes in `app/lib/router.dart`:

```text
/register
/registration/pending
```

Rules:

- `/register` and `/registration/pending` are accessible without auth.
- Logged-in user opening either redirects to `/today`.
- `sanitizeFrom` must preserve these public routes for auth redirect logic.

### 7.2 Registration provider

Add `app/lib/features/registration/registration_provider.dart`.

States:

```text
status: loading | enabled | disabled | error
submit: idle | busy | success | error
```

Field errors:

- username;
- email;
- password;
- confirm password.

Server error mapping:

| Error | UI |
|---|---|
| `409` username conflict | “That username is taken. Choose another.” |
| `409` email conflict | “That email is already in use.” |
| weak password | “Password must be at least 8 characters.” |
| rate limited | “Too many attempts. Try again in a few minutes.” |
| network | “Couldn’t reach the server. Check your connection and try again.” |
| disabled race | show registration disabled state |

### 7.3 Registration screen

Add:

- `app/lib/features/registration/registration_screen.dart`
- `app/lib/features/registration/widgets/registration_hero.dart`
- `app/lib/features/registration/pending_approval_screen.dart`

Required states:

1. Loading status.
2. Enabled form.
3. Disabled state.
4. Status/network error state.
5. Submit busy.
6. Submit success with pending navigation.
7. Submit error.

Form fields:

| Field | Required | Validation |
|---|---:|---|
| Username | Yes | 3–32 chars; start alphanumeric; then letters, digits, `_`, `.`, `-`. |
| Email | No | Valid email shape; max 254. |
| Password | Yes | Minimum 8. |
| Confirm password | Yes | Must match password. |

Validation timing:

- Username/email: blur or submit.
- Password helper: visible before submit.
- Password length: submit.
- Confirm password: blur and submit.
- Preserve values on server/network error.
- Prevent double submission.
- Focus first invalid field on submit failure.

### 7.4 Login screen changes

Update `app/lib/features/login/login_screen.dart`:

- Remove hardcoded `admin`.
- Prefill username from remembered username for current server.
- Keep password empty.
- Add visible secondary “Create account” action.
- Use `person_add_alt` or `how_to_reg`.
- Navigate to `/register`.

Update login provider/navigation:

- `signedIn` → `/today`.
- `pending` → `/registration/pending?source=login`.
- invalid credentials → generic login error.
- `account_suspended` → distinct suspended message, not pending screen.

---

## 8. Pending approval screen

Use one visual screen with source-dependent copy.

### 8.1 After registration

Title:

```text
Approval pending
```

Body:

```text
Your registration request was received. An administrator needs to approve
your account before you can sign in.
```

### 8.2 After login with correct password

Body:

```text
Your username and password are correct. An administrator still needs to
approve your account before you can sign in.
```

Optional secondary line:

```text
No action is needed from you right now.
```

Primary action:

```text
Back to sign in
```

Forbidden copy:

- “Check your email.”
- “Account verified.”
- “You’re all set.”
- “Confirmation complete.”

---

## 9. Admin UI

### 9.1 Placement

Keep current tabs:

1. Users
2. Shared recipes
3. Audit log

Add a separate card above the tab view:

- Title: **Self-registration**
- Status: **On** / **Off**
- Control: switch
- Helper: **Changes take effect immediately for new signups.**

No fourth tab.

### 9.2 Enable confirmation

```text
Enable self-registration?

Anyone who can reach this server will be able to request an account. Captcha and
email confirmation are not enabled. Continue only on a private or trusted
deployment.
```

Actions:

- Cancel
- Enable registration

### 9.3 Disable confirmation

```text
Disable self-registration?

New registrations will stop immediately. Accounts already pending approval
remain pending.
```

Actions:

- Cancel
- Disable registration

### 9.4 Behaviour

- Disable switch while request is in flight.
- Update card only from server-confirmed state.
- On failure, restore previous confirmed state and offer Retry.
- Invalidate audit list after successful toggle.
- Public status endpoint must reflect the new value immediately.

---

## 10. Registration artwork

### 10.1 Assets

Add under:

```text
app/assets/illustrations/registration/light/account_pending.svg
app/assets/illustrations/registration/dark/account_pending.svg
app/assets/illustrations/registration/README.md
```

Update `app/pubspec.yaml` to include:

```yaml
- assets/illustrations/registration/light/
- assets/illustrations/registration/dark/
```

### 10.2 Pending motif

Use:

- user outline;
- amber clock or hourglass;
- small green shield;
- calm blue/green wash;
- optional small sparkles for warmth.

Do not use:

- envelope as primary motif;
- large green success check;
- confetti;
- verified badge;
- final success styling.

### 10.3 Disabled motif

Use neutral lock/power-off styling:

- `onSurfaceVariant`;
- surface-container fill;
- no error red;
- message says admin disabled registration, not that user failed.

---

## 11. Team and agent setup

Implemented.

### New graphic agent

File:

```text
~/.config/opencode/agents/graphic-designer.md
```

Purpose:

- Creates and documents graphic assets.
- Uses `alibaba-token-plan/qwen4-max`.
- Default mode: `all`, so it is visible and workflow-launchable.
- Writes only `app/assets/**` and `docs/**`.
- Documents intended screen/state, sizing, semantics, and required pubspec wiring.

### Updated UX journey agent

File:

```text
~/.config/opencode/agents/ux-journey.md
```

Changed to:

- write documentation under `docs/**` only;
- visualise flows with Mermaid diagrams;
- still not write app/server code, tests, or assets.

### Updated workflow agent

File:

```text
~/.config/opencode/agents/workflow.md
```

Changed to:

- allow launching `graphic-designer`;
- add Artwork stage before implementation;
- pass artwork paths and required `pubspec.yaml` wiring to `coder`.

---

## 12. Test plan

### Server tests

Update or add:

- `server/tests/test_tenancy.py`
  - add admin registration routes to pinned allowlist.
- `server/tests/test_registration.py`
  - keep disabled `/register` indistinguishable from unknown path;
  - keep enabled registration pending behaviour;
  - ensure runtime reset between tests.
- `server/tests/test_registration_admin_toggle.py`
  - status endpoint enabled/disabled;
  - non-admin cannot GET/POST admin flag;
  - admin GET returns state;
  - admin POST persists state;
  - public status follows admin state;
  - register route follows admin state;
  - audit rows for enable and disable;
  - persistence across simulated restart.
- Migration test or startup test:
  - `app_runtime_flags` table exists;
  - seed row created from env when absent.

### Flutter widget tests

Add/update:

- `app/test/features/registration/registration_screen_test.dart`
  - status enabled/disabled/error;
  - disabled copy says admin disabled registration;
  - network failure does not claim admin disabled;
  - form validation;
  - successful register payload;
  - pending navigation;
  - no token stored;
  - conflict/weak/rate-limit/network states;
  - reduced motion;
  - dark and light theme;
  - keyboard-open layout;
  - wide layout.

- `app/test/features/registration/pending_approval_screen_test.dart`
  - register-source copy;
  - login-source credential-accepted copy;
  - deep-link generic copy;
  - back to login;
  - no email or success language;
  - artwork excluded from semantics.

- `app/test/features/login/login_screen_test.dart`
  - username not prefilled with `admin`;
  - remembered username prefills per server;
  - failed login does not remember;
  - `account_pending` routes to pending screen;
  - `401` stays generic;
  - `account_suspended` does not route to pending.

- `app/test/router_test.dart`
  - `/register` public route;
  - `/registration/pending` public route;
  - logged-in redirect to `/today`;
  - sanitized redirect preservation.

- `app/test/features/admin/admin_screen_test.dart`
  - admin card visible for admin;
  - non-admin gate unchanged;
  - tabs unchanged.

- `app/test/features/admin/admin_registration_card_test.dart`
  - on/off rendering;
  - confirmation text;
  - exact request payload;
  - busy/error/retry;
  - audit invalidation.

- Storage/auth tests
  - remembered username survives sign-out;
  - survives restart via fake storage;
  - is cleared by `clearAll`;
  - is per server URL.

---

## 13. Acceptance criteria

### Public user

- Login username field is empty on first use.
- `admin` is never prefilled.
- Last valid username is remembered per server.
- “Create account” is visible.
- If status says enabled, form appears.
- If status says disabled, user sees admin-disabled wording.
- If status cannot be checked, user sees a connection error, not admin-disabled.
- Registration success lands on approval-pending screen.
- Registration success stores no token.
- Pending login with correct password lands on approval-pending screen.
- Pending login copy explicitly says credentials are correct.
- `401` remains generic invalid credentials.
- `account_suspended` remains distinct.
- No copy promises email confirmation.

### Admin

- Registration control is separate from the three existing tabs.
- Non-admins do not see the control.
- Admin can enable and disable registration.
- Both actions require confirmation.
- Status changes affect new registrations immediately.
- Pending users remain pending when registration is disabled.
- Toggling writes audit entries.
- Runtime state persists across restart.

### Visual

- Pending artwork uses user + clock/hourglass + shield.
- No envelope-as-email, no success check, no confetti.
- Disabled state uses neutral style, not error red.
- Light/dark variants follow brand guide.
- Decorative artwork excluded from semantics.
- Reduced motion removes loops/transitions.

---

## 14. Verification commands

Run after implementation:

```bash
cd server && ruff check app tests alembic ../scripts
cd server && python -m pytest -q --cov=app --cov-fail-under=70
cd app && dart format --output=none --set-exit-if-changed .
cd app && flutter analyze --no-fatal-infos
cd app && flutter test --exclude-tags e2e
```

Manual QA:

1. Fresh app: username empty.
2. Successful login: username remembered after restart and sign-out.
3. Registration off: disabled state says admin disabled it.
4. Admin enables: status changes immediately; form appears.
5. Register user: pending screen appears; no token stored.
6. Pending user logs in: pending screen says credentials accepted.
7. Admin approves pending user: next login succeeds.
8. Admin disables: status endpoint reflects off; form submit race handled.
9. Server restart: runtime flag persists.
10. Dark mode, reduced motion, keyboard-open mobile layout, and wide layout checked.

---

## 15. Risks and assumptions

### Risk: public status endpoint reveals registration availability

Accepted deliberately. Without it, the UI cannot truthfully say an administrator
disabled registration.

### Risk: disabled `/register` remains indistinguishable from unknown path

Keep this. The status endpoint is the disclosure mechanism.

### Risk: process-local runtime override in multi-worker deployments

Document for v1. If deployed with multiple workers, a shared store or cache
invalidation mechanism is needed.

### Risk: existing tests assume disabled route hidden

Keep register route hidden; add separate tests for status endpoint and admin toggle.

### Risk: pending screen could be mistaken for email confirmation

Avoid envelope imagery and email wording. Use clock/hourglass/shield.

### Assumption: per-server remembered username

Preferred over one global remembered username because the app supports changing
server URLs.

---

## 16. Recommended execution order

1. Server runtime flag migration and resolver.
2. Public status endpoint.
3. Admin flag GET/POST and audit wiring.
4. Server tests.
5. Client auth storage for remembered username.
6. Client repository and login result handling.
7. Registration provider and screens.
8. Admin registration card.
9. Graphic-designer artwork pass.
10. Flutter tests and docs updates.
11. Full verification.
12. Manual QA matrix.
