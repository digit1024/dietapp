# Registration flows — UX specification

> **DESIGN DOCUMENT — intended behaviour.** This document specifies the user
> experience for self-registration, pending approval, disabled registration, and
> the admin registration switch. It is the companion to
> [BRAND_AND_GRAPHIC_GUIDELINES.md](BRAND_AND_GRAPHIC_GUIDELINES.md) for visual
> decisions and [REGISTRATION.md](REGISTRATION.md) for account lifecycle and
> backend extension points.
>
> Email confirmation now exists as an option ([EMAIL.md](EMAIL.md)): the email field is
> then required and a code screen follows the form. The rest of this document describes
> sign-up without it.
>
> Server registration is flag-gated and email confirmation/captcha remain out of
> scope. The flows below describe the product decision made for the next
> implementation, not behaviour that exists in the Flutter client today.

---

## 1. Decisions

| # | Decision | Consequence |
|---|---|---|
| 1 | “Create account” is always visible on login. | A user can find registration at any time. |
| 2 | Registration availability is checked before showing the form. | Requires a public status read; a bare `404` cannot prove an admin disabled registration. |
| 3 | Registration has a short form and one pending-approval result screen. | No onboarding wizard during registration; onboarding happens only after approval and login. |
| 4 | A correct-password login with `account_pending` navigates to the same pending screen with login-specific copy. | User receives explicit feedback that credentials were accepted. |
| 5 | The pending screen is named **Approval pending** / “Registration approval pending”. | Avoids implying email confirmation. |
| 6 | Username is remembered after valid use; never default to `admin`. | Login starts empty on first use and prefills the last valid username afterwards. |
| 7 | Admin registration control is a separate card, not a fourth tab. | Admin tabs remain Users / Shared recipes / Audit log. |
| 8 | The admin flag override persists across restart. | Env value is the seed/default; runtime admin choice wins afterwards. |
| 9 | Email confirmation and captcha remain out of scope. | No UI promises either; admin enable confirmation warns about the risk. |

---

## 2. Public user journey

```mermaid
flowchart TD
    L[Login screen] --> C[Create account]
    C --> S[Check registration status]
    S -- Enabled --> F[Registration form]
    S -- Disabled --> D[Registration disabled info]
    F --> V{Client validation}
    V -- Invalid --> F
    V -- Valid --> POST[POST register]
    POST -- 201 pending --> P[Approval pending]
    POST -- 409 / 400 / 429 / network --> E[Recoverable error]
    E --> F
    D --> L
    P --> L
```

### 2.1 Login entry

- Username field starts **empty**.
- Password field starts empty.
- Remove the hardcoded `admin` prefill.
- If a remembered username exists for the current server, prefill it.
- “Sign in” is the primary action.
- “Create account” is secondary but visible with an icon.
- Server URL and connection helpers stay secondary.

### 2.2 Remembered username

Remember the username only after a server-valid event:

- successful login (`200`);
- successful registration (`201`);
- correct-password login that returns `account_pending` (`403`).

Do **not** remember after wrong password, unknown username, network failure, or
validation failure.

Preferred storage shape: last valid username **per server URL**, because the
client supports changing servers. If per-server storage is not practical, store
one global value and clear it when the server URL changes.

The remembered value must survive sign-out and app restart. It is not a
credential; do not remember or expose the password.

---

## 3. Registration availability

### 3.1 Why a status read is needed

Today the disabled `/register` route deliberately does not exist: it answers
like an unknown path and is absent from the OpenAPI schema. A `404` can mean
“registration disabled”, wrong server URL, stale deployment, or a proxy issue.
The client cannot truthfully say “an administrator disabled registration” from
that response alone.

Intended contract:

- Add a public status read, e.g. `GET /api/v1/registration/status`.
- Response carries only `enabled` and, optionally, a stable code/message.
- The admin runtime override and env default resolve to the same value used by
  the registration route.
- Status is `Cache-Control: no-store`.
- Status failure is not the same as disabled.

This intentionally makes registration discoverable. That is an accepted
product tradeoff for clear user feedback.

### 3.2 Disabled screen

When status says disabled, show:

> **Registration is disabled**  
> An administrator has disabled self-registration on this server. Ask the
> administrator to enable it or create an account for you.

Primary action: **Back to sign in**. Use a neutral lock/power icon, not an error
icon or red styling.

When status cannot be checked:

> **Cannot check registration availability**  
> The server could not be reached. Check the server URL or your connection, then
> try again.

Provide **Retry** and **Back to sign in**. Do not claim an admin disabled it.

### 3.3 Race condition

If status was enabled when the form opened but an admin disables registration
before submit, the submit error uses the same disabled screen. Copy may say:

> Registration was disabled while you were filling out the form.

---

## 4. Registration form

### 4.1 Fields

| Field | Required | Rule |
|---|---|---|
| Username | Yes | 3–32 chars; start alphanumeric; then letters, digits, `_`, `.`, `-`. |
| Email | No | Valid email shape; max 254 chars. |
| Password | Yes | Minimum 8 chars. |
| Confirm password | Yes | Must match password. Client-side only. |

### 4.2 Validation timing

- Username/email: validate after field blur or submit, not every keystroke.
- Password length: validate on submit; show a helper before submit.
- Confirm password: validate after confirm field blur and on submit.
- On submit failure, focus the first invalid field and announce the error.
- Preserve all entered values on network/server errors.

### 4.3 Submit states

- Busy button with spinner; prevent double submission.
- No token is stored after successful registration.
- No automatic sign-in.
- Remember the submitted username for the login screen.

---

## 5. Pending approval result

The same visual screen is used for two entry points, with different copy.

### 5.1 After registration

> **Approval pending**  
> Your registration request was received. An administrator needs to approve
> your account before you can sign in.

### 5.2 After login attempt with correct password

> **Approval pending**  
> Your username and password are correct. An administrator still needs to
> approve your account before you can sign in.

Both variants may show a small secondary line:

> No action is needed from you right now.

Primary action: **Back to sign in**.

Never say:

- “Check your email.”
- “You’re all set.”
- “Account verified.”
- “Confirmation complete.”

The illustration uses user outline + clock/hourglass + small shield. No
envelope-as-email, no large green check, no confetti.

---

## 6. Login after registration

```mermaid
stateDiagram-v2
    [*] --> Login
    Login --> Register: Create account
    Register --> Pending: 201 pending
    Pending --> Login: Back to sign in

    Login --> Active: 200 + token
    Active --> Today: onboarding gate

    Login --> PendingVerified: 403 account_pending
    PendingVerified --> Pending: credentials accepted,<br/>show approval copy

    Login --> BadCredentials: 401
    Login --> Suspended: 403 account_suspended

    note right of PendingVerified
      account_pending is returned only after
      the password is verified. No token is issued.
    end note
```

### 6.1 Trigger rules

- Navigate to pending only for the stable error code `account_pending`.
- Do not navigate on all `403`s.
- Do not navigate on `401`; show the generic invalid-credentials message.
- Do not navigate for `account_suspended`; that is a distinct state.
- Do not parse the server message for routing decisions.
- Remember the username on `account_pending`, because credentials were valid.

### 6.2 After approval

There is no safe status-check endpoint for a logged-out user to query with a
password. The pending screen therefore does not poll.

The user returns to login and signs in again. After approval, login returns a
token and the normal onboarding gate applies (`ONBOARDING.md` §3).

---

## 7. Admin registration control

### 7.1 Placement

The Administration screen keeps its existing three tabs:

1. Users
2. Shared recipes
3. Audit log

Registration is a separate status card outside the tab bar:

- Title: **Self-registration**
- Status: **On** / **Off**
- Control: switch
- Helper: **Changes take effect immediately for new signups.**

No fourth tab. No trusted-deployment technical gate.

### 7.2 Enable flow

When switching from off to on, require confirmation:

> **Enable self-registration?**  
> Anyone who can reach this server will be able to request an account. Captcha
> and email confirmation are not enabled. Continue only on a private or trusted
> deployment.

Actions: **Cancel**, **Enable registration**.

### 7.3 Disable flow

When switching from on to off, require confirmation:

> **Disable self-registration?**  
> New registrations will stop immediately. Accounts already pending approval
> remain pending.

Actions: **Cancel**, **Disable registration**.

### 7.4 Result

- Disable controls while the request is in flight.
- On success, update the card from server-confirmed state and write an audit row.
- On failure, keep the previous confirmed state and offer Retry.
- Refresh the audit view/list after a successful change.
- The public status read must immediately reflect the new state.

---

## 8. Error and copy table

| Situation | User-facing copy |
|---|---|
| Registration disabled | “An administrator has disabled self-registration on this server. Ask the administrator to enable it or create an account for you.” |
| Status check failed | “The server could not be reached. Check the server URL or your connection, then try again.” |
| Duplicate username | “That username is taken. Choose another.” |
| Duplicate email | “That email is already in use.” |
| Weak password | “Password must be at least 8 characters.” |
| Invalid username | “Use 3–32 characters. Start with a letter or number; letters, numbers, dot, dash and underscore are allowed after that.” |
| Password mismatch | “Passwords do not match.” |
| Rate limited | “Too many attempts. Try again in a few minutes.” |
| Network failure | “Couldn’t reach the server. Check your connection and try again.” |
| Pending login | “Your username and password are correct. An administrator still needs to approve your account before you can sign in.” |
| Suspended login | Use the existing distinct suspended-account message. |
| Wrong credentials | “Invalid username or password.” |

---

## 9. Edge cases

- Status enabled, then admin disables while form is open → submit shows disabled state.
- Status disabled, then admin enables while disabled screen is open → Retry re-checks status.
- Pending screen opened by deep link with no context → generic approval-pending copy.
- Logged-in user opens `/register` or pending URL → redirect to `/today`.
- Pending user signs in repeatedly → same pending screen each time; no token.
- Admin approves while pending screen is open → user returns to login and signs in.
- Server URL changes → remembered username is scoped to that server or cleared.
- Reduced motion → no confetti, no loop, no transitions.
- Keyboard open → hero shrinks/drops; CTA remains visible.

---

## 10. Verification checklist

- [ ] Login has no hardcoded `admin` value.
- [ ] Username persists after login, registration, and pending login; survives restart/sign-out.
- [ ] Username is not persisted after failed credentials.
- [ ] Status enabled → form shown.
- [ ] Status disabled → disabled-info screen with admin wording.
- [ ] Status failure → network error, not disabled claim.
- [ ] Registration success → pending screen, no token stored.
- [ ] Correct-password pending login → pending screen with credential-accepted copy.
- [ ] `401` → generic invalid credentials.
- [ ] `account_suspended` → suspended state, not pending screen.
- [ ] Admin card separated from tabs.
- [ ] Enable/disable confirmation dialogs present.
- [ ] Audit entry written after each toggle.
- [ ] Flag persists across restart.
- [ ] Reduced motion and dark mode verified.
