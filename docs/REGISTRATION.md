# REGISTRATION — design document for self-service onboarding

> **This is a DESIGN DOCUMENT for future work, not a description of current
> behaviour.** Self-registration is **scaffolded but disabled by default**
> (`REGISTRATION_ENABLED=false` is the startup default). The captcha and email-
> confirmation steps are **deliberate stubs**, and the on/off switch can now be
> flipped at runtime by an admin (the stored override wins over the env default;
> see §2.1). Read this before enabling registration on any internet-reachable
> deployment. For what actually runs today, see §2 and docs/STACK.md §5.

> **Update 2026-12-28 (owner decision): approval is a setting.** The server now has an
> approval mode, `manual` (default, everything below) or `automatic`: a new account is
> active at once and the app signs it in. `GET /registration/status` and the admin
> endpoint return `{"enabled", "approval"}`; the admin panel changes both immediately;
> `REGISTRATION_APPROVAL` is only the first-time default. Accounts already pending stay
> pending. Where this document says "do not auto-approve", that decision was replaced
> for the public server, with these limits instead: `REGISTER_PER_IP_MAX` accounts per
> address and `REGISTER_DAILY_MAX` on the whole server in 24 hours (429
> `signup_limit_reached`), the login attempt budget, reserved names, names that differ
> only by case, and per-account storage limits. The per-address limit needs a correct
> client address (DEPLOY §8). Captcha is still a stub.

> **Update: email confirmation is implemented** as an option, off by default:
> [EMAIL.md](EMAIL.md). It replaces §4 and the "stub" notes about email below. A new
> account is `unconfirmed` until the user types the code from the mail, then `pending` or
> `active` according to the approval mode, so admins only review proven addresses.

Companion to [STACK.md](STACK.md) (conventions), [DEPLOY.md](DEPLOY.md)
(operations), [REGISTRATION_FLOWS.md](REGISTRATION_FLOWS.md) (intended UX), and
[BRAND_AND_GRAPHIC_GUIDELINES.md](BRAND_AND_GRAPHIC_GUIDELINES.md) (visual
system). The owner's decision: users will eventually self-register behind a
**captcha** and an **admin approval** step, but that is out of scope for the
current phase because it would balloon the change. So the state machine, the
flag, and the extension points are in place now; the anti-abuse plumbing is
documented here for whoever picks it up.

---

## 1. Intended end-state flow

```
                        ┌─────────────────────────────────────────────┐
   public signup form   │  1. POST /api/v1/register                    │
   ───────────────────► │     { username, password, email,             │
                        │       captcha_token }                        │
                        └───────────────┬─────────────────────────────┘
                                        │
                    2. verify captcha  ▼  (STUB — §3)
                    server-side against provider
                                        │
                    3. create user      ▼  status = 'pending'
                       + issue email confirmation token (STUB — §4)
                                        │
                    4. user clicks      ▼  email link → token confirmed
                       confirmation link   (marks the address as real)
                                        │
                    5. admin reviews    ▼  GET /api/v1/admin/users
                       the pending queue   POST /admin/users/{id}/approve
                                        │
                    6. approve          ▼  status = 'active',
                                          approved_at, approved_by
                                        │
                    7. user logs in     ▼  POST /api/v1/login → token
```

State machine (already enforced by the `ck_users_status` CHECK constraint):

```
  register ──► pending ──approve──► active ──suspend──► suspended
                  │                    ▲                     │
                  │                    └────reactivate───────┘
                  └── (a pending account can also be suspended/rejected)
```

- `pending` and `suspended` accounts **cannot log in** and their tokens (if
  any were ever issued) are rejected per request — see STACK.md §5.
- Only `active` accounts get a token.
- Approval is an admin action and writes an `admin_audit_log` row.

---

## 2. What is implemented today

| Piece | Status | Where |
|---|---|---|
| `POST /api/v1/register` route | Implemented, **flag-gated** (persisted runtime switch) | `routers/auth.py` |
| `REGISTRATION_ENABLED` flag | **Startup default only** — seeded into `app_runtime_flags` once | `config.py`, migration `0006_runtime_flags` |
| Flag off → `404` (indistinguishable from an unknown route) | Implemented | `routers/auth.py` |
| Public status read `GET /api/v1/registration/status` | Implemented (§2.1) | `routers/auth.py`, `runtime_flags.py` |
| Admin control `GET`/`POST /api/v1/admin/registration` + audit | Implemented (§2.1) | `routers/admin.py`, `runtime_flags.py` |
| Admin override persists across restart | Implemented | `app_runtime_flags` |
| Flag on → create a `pending` account, cannot log in until approved | Implemented | `users.register` |
| `user_settings` row created with the account | Implemented | `users.create_user` |
| Username/email uniqueness → clean `409` (no DB error leak) | Implemented | `users.create_user` → `routers/errors.py` |
| Minimum password length (8) | Implemented | `users.MIN_PASSWORD_LENGTH` |
| Registration shares the login rate-limit budget per IP | Implemented | `deps.RateLimitMiddleware` |
| Admin approval/suspend/reactivate + audit | Implemented | `/api/v1/admin/*`, `users.py` |
| Admin approval panel (accounts, approve/suspend, audit) | Implemented (B5) | `app/lib/features/admin/` |
| **Captcha challenge** | **STUB — accepts everything** | `users.verify_captcha` (§3) |
| **Email confirmation** | **STUB — no-op** | `users.queue_email_confirmation` (§4) |
| Public self-service signup UI | Not built — intended UX in [REGISTRATION_FLOWS.md](REGISTRATION_FLOWS.md) | — |

The registration response is the same whitelisted account object as `GET /me`
(no `password_hash`), with `status: "pending"`.

### 2.1 The runtime switch: status, admin control, persistence

The on/off switch is **persisted**, so an admin can change it without a redeploy
and it survives a restart:

```
env REGISTRATION_ENABLED ──seed once (migration 0006)──► app_runtime_flags
                                                          registration_enabled
admin POST /api/v1/admin/registration ──upsert──────────► (wins from now on)
```

- **`REGISTRATION_ENABLED` is only the startup default.** Migration
  `0006_runtime_flags` inserts `registration_enabled` from it **only when the
  row is absent** — an existing override is never overwritten. Changing the env
  variable therefore does not re-enable (or re-disable) a deployment whose
  override has been written.
- **`app/runtime_flags.py` is the single resolver.** The public status route,
  the admin routes, and the flag-gated `/register` route all read it. It never
  imports FastAPI, and it keeps the resolved value in an in-process cache
  (correct for the single-container deployment; see the caveat below).
- **`GET /api/v1/registration/status`** (public, unauthenticated) returns
  `{"enabled": bool}` and **always exists**, whatever the switch says. It is the
  only disclosure of the state: it reports the boolean and nothing else — no
  actor, no timestamp, no reason. `Cache-Control: no-store` comes from the
  existing `/api` middleware.
- **`GET` / `POST /api/v1/admin/registration`** (admin only) return the resolved
  state; `POST` with `{"enabled": bool}` persists the override and writes one
  `admin_audit_log` row (`registration.enable` / `registration.disable`,
  `target_user_id` NULL, detail `enabled=true|false`) in the **same
  transaction**. The in-memory value changes only after the commit, so a failed
  write leaves the reported state unchanged. Neither route reads user data.
- **While disabled, `/register` stays indistinguishable from an unknown path.**
  It is not merely refused: the route returns `Match.NONE`, so it answers
  `404`/`405` byte-for-byte like a typo and is absent from `/openapi.json`. A
  successful toggle rebuilds that advertisement. Clients must use the status
  endpoint — never the register response — to learn that an administrator
  disabled registration; a submit that loses the race should show the disabled
  state.
- **Single process only.** The override is cached per process. The v1
  deployment is one uvicorn container, so this is exact; running multiple
  workers/replicas would need a shared store or an explicit invalidation signal
  first (docs/DEPLOY.md §9).

---

## 3. EXTENSION POINT — captcha challenge (not implemented)

**Where it plugs in:** `app/users.py :: verify_captcha(token, settings)`. It is
called by `users.register` **before** `create_user`, and the router already
forwards the client's `captcha_token` into it. Today the stub returns `True`
for any input so the pending→approved state machine is fully testable.

**What an implementation must do:**

1. **Verify server-side.** Send the client-supplied `token` to the provider's
   `siteverify` endpoint (or run the self-hosted challenge check) with the
   provider **secret key from `Settings`** — never from the client, never
   hardcoded. Return `False` on any failure, timeout, or replay.
2. **Bind to this request.** Check the provider's expected-action/origin and,
   where supported, that the token has not been used before (providers issue
   short-lived single-use tokens — do not add your own reuse window on top).
3. **Fail closed.** A provider outage must reject registration, not wave it
   through. Raise/return so `register` aborts before any row is written. The
   domain error (`CaptchaRejected`) already maps to a clean `400`
   `captcha_rejected` envelope.
4. **Do not trust the client.** A "captcha passed" boolean from the browser is
   meaningless; only the server-side siteverify result counts.

**Provider choice (security considerations):**

- **Cloudflare Turnstile** — free, privacy-friendly (no cookies, minimal PII),
  good for a self-hosted/EU deployment; strong default for this project.
- **hCaptcha** — privacy-focused, pays out for solved challenges; a solid
  Turnstile alternative.
- **reCAPTCHA v3** — ubiquitous but scores users via Google profiling; weakest
  privacy posture, avoid on a health-adjacent app (diet data) if a
  privacy-respecting option works.
- **Self-hosted proof-of-work** (e.g. an Altcha-style challenge) — no third
  party, but weaker against distributed human-powered farms.

Whatever is chosen, add its secret to `Settings` (and `.env.example`, per
STACK.md §10), keep the verification in `users.py` (business layer, no FastAPI
knowledge), and cover it with a happy-path **and** a rejection test.

---

## 4. EXTENSION POINT — email confirmation (not implemented)

**Where it plugs in:** `app/users.py :: queue_email_confirmation(row)`. It is
called by `users.register` **after** the pending row is created. Today it is a
documented no-op (no mail transport is configured).

**What an implementation must do:**

1. **Store a single-use, expiring token hash** against the pending account
   (never the raw token; store `sha256(token)` and compare with
   `hmac.compare_digest`). Suggested lifetime: 24–72 h.
2. **QUEUE the mail, do not send inline.** Sending in the request path couples
   signup latency and reliability to a third-party SMTP/API and leaks account
   existence via timing. Enqueue a job; return immediately.
3. **Confirm before approval is meaningful.** The intended flow marks the
   address as real *before* the account surfaces in the admin approval queue,
   so admins are not reviewing signups from bogus addresses. Decide and
   document whether an unconfirmed pending account is visible to admins or
   auto-expires.
4. **Never raise for a successfully created user.** A mail failure must not
   roll back the account; retry out-of-band.

Consider a dedicated `email_confirmations` table (token_hash, user_id,
expires_at, consumed_at) rather than overloading `users`; that keeps the
single-use/expiry logic out of the account row and is trivially auditable.

---

## 5. Security considerations

- **Rate limiting.** Registration is an account-factory and mail-relay abuse
  target. It already shares the per-IP login budget (`LOGIN_RATE_LIMIT_MAX`)
  under its own key space. Consider a **separate, stricter** signup budget and
  a per-email-domain limit before enabling publicly. All limiters are
  in-process (single container) — move them to a shared store before scaling
  out (STACK.md §5).
- **Username enumeration.** Login already returns identical `401`s for
  unknown-user and wrong-password (STACK.md §5). Registration inherently
  reveals *whether a username is taken* via the `409` — accept this (it is
  unavoidable for usable signup) but keep the message generic ("Username
  already exists"), never confirm an email is registered, and throttle so the
  leak cannot be scraped at speed.
- **Registration availability is public by design.** `GET
  /api/v1/registration/status` says whether self-registration is open — without
  it the UI cannot truthfully say an administrator disabled signup. The boolean
  (and only the boolean) is accepted disclosure; it names no account, actor, or
  reason, and `/register` itself stays indistinguishable from an unknown path
  while the switch is off.
- **Admin approval is the human gate.** Captcha stops naive bots; email
  confirmation stops disposable-address spam; **admin approval** is what makes
  this a controlled community. Do not auto-approve. The approval action is
  audited.
- **CAPTCHA + email are both needed.** Captcha alone still lets a human create
  unlimited pending accounts; email alone is trivially farmed. The two stubs
  are complementary, not redundant.
- **Secrets.** Provider secret keys and any SMTP credentials go through
  `Settings`/`.env` (never committed), per STACK.md §10.
- **Do not weaken the pending gate.** A `pending` account must never receive a
  token, and the per-request DB status check (STACK.md §5) must keep rejecting
  it even if a token were somehow issued.

---

## 6. Invite codes — the middle ground worth considering

This project previously had a 6-digit **pairing-code** mechanism (removed in
phase A1 along with the `pairing_codes` table and `POST /api/v1/auth/pair`).
That specific feature — pairing a pre-authenticated device — is **not** coming
back and is unrelated to signup.

But the *shape* is a good fit for controlled onboarding: a **short-lived,
hashed invite code** that an admin (or an existing member) mints and hands to
a specific person, who must present it to register. It sits between the two
extremes we have today:

- **Admin-created accounts** (implemented): fully controlled, but every user
  is a manual admin task — does not scale and puts the admin in the credential
  loop.
- **Open registration** (this document): scales, but needs captcha + email +
  approval to be safe, and even then is open to the world.
- **Invite codes** (proposed middle ground): the admin/member issues N codes
  out-of-band; registration requires a valid, unexpired, unused code. This
  caps growth to who you actually invited, drastically reduces the bot/spam
  surface (often enough to skip or lighten captcha), and keeps a human in the
  loop without a per-account admin task.

If pursued, follow the security rules the removed pairing codes got right:
store only a **hash** of the code (`sha256`, compare with `compare_digest`),
make codes **single-use** and **short-lived** (minutes-to-hours for pairing,
days for invites), scope them to an issuer, and record issuance/redemption in
`admin_audit_log`. Model it as its own table (e.g. `invite_codes`: code_hash,
created_by, expires_at, redeemed_by, redeemed_at) — do **not** resurrect the
old device-pairing endpoint or table, which solved a different problem.

Invite codes are **not implemented** and are noted here only as the natural
next step for a small, trust-based community that wants more control than open
registration but less overhead than admin-created accounts.
