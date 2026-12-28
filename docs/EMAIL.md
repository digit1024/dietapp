# EMAIL: verified addresses and password reset

Off by default. With mail settings, users can reset a forgotten password and add an
address in Settings. With `EMAIL_VERIFICATION_REQUIRED=true`, sign-up also needs an address
that the user proves with a code. Code: `server/app/mailer.py` (delivery),
`account_email.py` (rules), `mail_texts.py` (words), `routers/email.py`.

## Settings

| `.env` name | Default | Meaning |
|---|---|---|
| `SMTP_HOST` | empty | Empty = no mail at all |
| `SMTP_PORT` | `587` | |
| `SMTP_TLS` | `starttls` | `starttls` (587) or `implicit` (465). The certificate is always verified; there is no unencrypted mode |
| `SMTP_USERNAME`, `SMTP_PASSWORD` | empty | Both or neither |
| `MAIL_FROM_ADDRESS` | empty | Required with `SMTP_HOST` |
| `MAIL_FROM_NAME` | `Diet Tracker` | |
| `PUBLIC_BASE_URL` | empty | Required with `SMTP_HOST`: the https origin, no path. For the privacy link in the footer |
| `EMAIL_VERIFICATION_REQUIRED` | `false` | Needs all of the above |
| `MAIL_DAILY_MAX` | `90` | All mail in 24 hours. Sign-ups may use two thirds, so resets keep working |
| `MAIL_PER_ADDRESS_MAX` | `5` | To one address in 24 hours |
| `MAIL_PER_IP_MAX` | `10` | Requests that send mail, per client address (or signed-in user) in 24 hours |
| `UNCONFIRMED_ACCOUNT_HOURS` | `24` | Never-confirmed accounts are deleted after this |

Incomplete settings stop the server at startup with the names of what is missing. The
message never contains values.

## Why a code and not a link

The user types six digits into the app that asked for them. That works the same on Android
and the web without app links, and mail scanners that open every link cannot use it up.
Because a code is short, it is protected by:

- 15 minutes, one use, five attempts (counted before comparing), 60 seconds between codes;
- only an HMAC with a server key is stored, because a plain hash of six digits is trivially
  reversed. Changing `JWT_SECRET` therefore invalidates open codes;
- the caps above and the login attempt budget.

## Flows

| Flow | Calls | Notes |
|---|---|---|
| Sign up | `POST /register` with `email_code: true`, then `/registration/confirm` | Status `unconfirmed` until confirmed, then `active`, or `pending` with manual approval. Admins cannot approve an unconfirmed account |
| New code | `POST /registration/resend` | Needs the password |
| Forgotten password | `POST /password-reset`, `/password-reset/confirm` | Only for **confirmed** addresses of active or pending accounts |
| Add or change address | `POST /me/email`, `/me/email/confirm` | Password first, code to the new address, notice to the old one |

**Nothing reveals whether an address is registered.** Sign-up and "change address" answer
the same for a taken address; its owner gets a mail that says so. A reset request always
answers 202, and the lookup happens after the answer. Usernames are different: a taken one is
reported, because sign-up is unusable otherwise. **With verification off, `/register` still
answers 409 for a taken address**: without mail there is no other way to tell its owner.

**Proven beats claimed.** Addresses from before this feature are unproven. They cannot reset
a password, and if somebody else proves the address, it is removed from the old account.

**A completed reset ends every way in**: all sessions (`users.session_epoch`, claim `ver`),
personal access tokens and MCP/OAuth grants, because an intruder may have left a token
behind. An ordinary password change while signed in still keeps them (docs/MCP.md).

**Older apps** get 403 `update_required` at sign-up and 403 `email_unconfirmed` at sign-in,
with a message that points to an update or the web version.

**Language**: the user's `language` setting, else the language the app sent, else English.

## Operation

- Mail is sent by one in-process worker, never in a request: 15-second timeout, two
  retries for temporary errors. Mail still queued at a restart is lost; users ask again.
- Logs contain an error class and an SMTP code, never an address, a code or a reply text.
- Admin panel: a line shows whether mail works, today's count and the last error, with a
  *Send test* button (to the admin's own address). The state starts fresh at each restart.
- Clean-up runs inside the server every hour and at every start. `mail_sends` keeps keyed
  hashes of addresses for two days.
- Someone can use up the daily sign-up mails, or five reset mails for one address. That
  blocks those functions for a day; nothing worse. A captcha is the next step if it happens.

## DNS records

Use a **subdomain only for this**, for example `mail.example.com`. Then no existing record
changes: not the MX of the main domain, which receives its mail, and not its SPF record.

For Resend, enter `mail.example.com` as the domain and add **exactly the values it shows**.
They look like this ([source](https://resend.com/docs/dashboard/domains/cloudflare)):

| Type | Name (in the zone `example.com`) | Value | For |
|---|---|---|---|
| MX, priority 10 | `send.mail` | `feedback-smtp.REGION.amazonses.com` | bounces |
| TXT | `send.mail` | `v=spf1 include:amazonses.com ~all` | SPF |
| TXT | `resend._domainkey.mail` | `p=…` | DKIM |
| TXT | `_dmarc.mail` | `v=DMARC1; p=none` | DMARC |

- The MX record is for `send.mail` only. **Do not add or change an MX for the main domain.**
- A name may have only one SPF record. `send.mail` is new, so there is no conflict.
- If `_dmarc.example.com` already exists it also covers the subdomain; the last row is then
  optional. After some weeks of good delivery, tighten `p=none` to `p=quarantine`.
- In Cloudflare, records that Resend shows as CNAME must be "DNS only" (grey cloud).
- Leave open and click tracking **off** (Resend's default): the policy promises no tracking.
- Resend's free plan allows 100 mails per UTC day and 3,000 per month, received ones
  included; 90 a day stays below both.
