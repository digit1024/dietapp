"""Proving an email address: sign-up, password reset, changing the address.

A six-digit code, not a link. The code is typed into the app that asked for it, so it
works the same on Android and the web without app links, and a mail scanner that opens
every link cannot use it up. Being short, it is protected by everything around it:
an HMAC with a server key in the database, 15 minutes, one use, five attempts, a
cooldown, and caps per address, per client and per day.

**No answer reveals whether an address has an account.** Sign-up and "change address"
do the same work for a taken address, but its owner gets a notice instead of a code,
and nobody ever learns the code. A reset request only queues a job; the lookup happens
after the answer has gone out.

Unlike users.py this module reads one user setting, the language, to write the mail.
"""

import asyncio
import hashlib
import hmac
import logging
import re
import secrets
from contextlib import asynccontextmanager
from functools import partial

from . import mail_texts, mailer, users
from .db import get_pool

log = logging.getLogger("dietapp.mail")

CODE_TTL_MINUTES = 15
MAX_ATTEMPTS = 5
COOLDOWN_SECONDS = 60
CLEANUP_INTERVAL_SECONDS = 3600

# Warnings to an owner. They must not be suppressed by using up the address's cap.
NOTICES = ("password_changed", "email_changed")

# Stricter than users' stored addresses: this one is put into a mail header.
_SENDABLE = re.compile(
    r"\A[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]{1,64}"
    r"@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)+\Z"
)


class EmailError(users.UserError):
    pass


class MailDisabled(EmailError):
    """This server has no mail settings."""


class EmailRequired(EmailError):
    pass


class InvalidEmail(EmailError):
    pass


class InvalidCode(EmailError):
    """Wrong, expired, used, never sent, too many attempts: one answer for all."""


class CodeCooldown(EmailError):
    pass


class MailLimitReached(EmailError):
    """The server's daily mail budget is used up. Says nothing about an address."""


def check_address(email: str | None) -> str:
    email = (email or "").strip()
    if not email:
        raise EmailRequired("an email address is required")
    if len(email) > 254 or ".." in email or not _SENDABLE.match(email):
        raise InvalidEmail("not an address mail can be sent to")
    return email


def _key(settings, label: bytes) -> bytes:
    return hmac.new(settings.jwt_secret.encode(), label, hashlib.sha256).digest()


def _code_hash(settings, user_id: int, purpose: str, email: str, code: str) -> str:
    # Keyed: a plain hash of six digits is undone by trying a million of them.
    text = f"{purpose}\n{user_id}\n{email.lower()}\n{code}"
    return hmac.new(_key(settings, b"email-code"), text.encode(), hashlib.sha256).hexdigest()


def _address_hash(settings, email: str) -> str:
    return hmac.new(
        _key(settings, b"mail-address"), email.lower().encode(), hashlib.sha256
    ).hexdigest()


# --- budgets -----------------------------------------------------------------


def _daily_limit(settings, kind: str) -> int:
    # Sign-ups may use two thirds, so that a flood of them cannot stop resets.
    return settings.mail_daily_max * 2 // 3 if kind == "signup" else settings.mail_daily_max


async def _sent_today(conn) -> int:
    cur = await conn.execute(
        "SELECT count(*) AS n FROM mail_sends WHERE created_at > now() - interval '1 day'"
    )
    return (await cur.fetchone())["n"]


async def require_budget(conn, settings, kind: str) -> None:
    """Checked before anything about the address is known."""
    if not settings.mail_enabled:
        raise MailDisabled("mail is not set up")
    if await _sent_today(conn) >= _daily_limit(settings, kind):
        raise MailLimitReached("daily mail limit reached")


async def _reserve(conn, settings, email: str, kind: str) -> bool:
    """Count one mail against the caps, or refuse. Only the single mail worker and
    the admin's test call this, so check and insert need no lock."""
    if await _sent_today(conn) >= _daily_limit(settings, kind):
        log.warning("mail not sent: daily limit reached")
        return False
    address = _address_hash(settings, email)
    if kind not in NOTICES:
        cur = await conn.execute(
            "SELECT count(*) AS n FROM mail_sends WHERE address_hash = %s"
            " AND created_at > now() - interval '1 day'",
            (address,),
        )
        if (await cur.fetchone())["n"] >= settings.mail_per_address_max:
            log.warning("mail not sent: limit for one address reached")
            return False
    await conn.execute(
        "INSERT INTO mail_sends (address_hash, kind) VALUES (%s, %s)", (address, kind)
    )
    return True


# --- codes -------------------------------------------------------------------


async def _request(conn, user_id: int, purpose: str, email: str) -> bool:
    """Note that a code is wanted. False while the cooldown runs. A code sent
    earlier stops working: the address may be another one now."""
    cur = await conn.execute(
        "INSERT INTO email_codes (user_id, purpose, email) VALUES (%s, %s, %s)"
        " ON CONFLICT (user_id, purpose) DO UPDATE SET email = EXCLUDED.email,"
        " code_hash = NULL, expires_at = NULL, attempts = 0, requested_at = now()"
        " WHERE email_codes.requested_at <= now() - make_interval(secs => %s)",
        (user_id, purpose, email, COOLDOWN_SECONDS),
    )
    return cur.rowcount == 1


async def _issue(conn, settings, user_id: int, purpose: str, email: str) -> str:
    code = f"{secrets.randbelow(10**6):06d}"
    await conn.execute(
        "UPDATE email_codes SET code_hash = %s, attempts = 0,"
        " expires_at = now() + make_interval(mins => %s)"
        " WHERE user_id = %s AND purpose = %s AND email = %s",
        (_code_hash(settings, user_id, purpose, email, code), CODE_TTL_MINUTES,
         user_id, purpose, email),
    )
    return code


async def _redeem(conn, settings, user_id: int, purpose: str, code: str) -> str:
    """Use up the code and return the address it proves. Raises InvalidCode."""
    # Counted before comparing, in its own committed statement: parallel guesses
    # cannot share an attempt.
    cur = await conn.execute(
        "UPDATE email_codes SET attempts = attempts + 1"
        " WHERE user_id = %s AND purpose = %s AND code_hash IS NOT NULL"
        " AND expires_at > now() AND attempts < %s RETURNING email, code_hash",
        (user_id, purpose, MAX_ATTEMPTS),
    )
    row = await cur.fetchone()
    if row is not None and hmac.compare_digest(
        row["code_hash"], _code_hash(settings, user_id, purpose, row["email"], code)
    ):
        cur = await conn.execute(
            "DELETE FROM email_codes WHERE user_id = %s AND purpose = %s AND code_hash = %s",
            (user_id, purpose, row["code_hash"]),
        )
        if cur.rowcount == 1:  # the other of two simultaneous uses gets 0
            return row["email"]
    raise InvalidCode("the code is wrong or no longer valid")


# --- mail jobs (run by the mail worker, after the answer went out) -------------


async def _other_owner(conn, email: str, user_id: int):
    """Another account that has PROVEN this address."""
    cur = await conn.execute(
        "SELECT id, username FROM users WHERE lower(email) = lower(%s)"
        " AND id <> %s AND email_verified_at IS NOT NULL LIMIT 1",
        (email, user_id),
    )
    return await cur.fetchone()


async def _language(conn, user_id: int, fallback: str | None) -> str:
    """What the account chose, else what the app asked in."""
    cur = await conn.execute(
        "SELECT preferences->>'language' AS lang FROM user_settings WHERE user_id = %s",
        (user_id,),
    )
    row = await cur.fetchone()
    return mail_texts.language(row and row["lang"], fallback)


async def _mail(settings, to: str, kind: str, lang: str, **values) -> None:
    subject, text, body = mail_texts.render(
        kind, lang, settings.public_base_url, minutes=CODE_TTL_MINUTES, **values
    )
    await mailer.service().send(mailer.build_message(settings, to, subject, text, body))


async def _send_code(settings, user_id: int, purpose: str, lang: str | None) -> None:
    async with get_pool().connection() as conn:
        cur = await conn.execute(
            "SELECT u.username, c.email FROM email_codes c JOIN users u ON u.id = c.user_id"
            " WHERE c.user_id = %s AND c.purpose = %s",
            (user_id, purpose),
        )
        row = await cur.fetchone()
        if row is None or not await _reserve(conn, settings, row["email"], purpose):
            return
        owner = None if purpose == "reset" else await _other_owner(conn, row["email"], user_id)
        if owner is not None:
            kind, username, code = "already_registered", owner["username"], ""
            language = await _language(conn, owner["id"], lang)
        else:
            kind, username = purpose, row["username"]
            code = await _issue(conn, settings, user_id, purpose, row["email"])
            # A brand-new account has no choice of its own yet.
            language = await _language(conn, user_id, lang)
    await _mail(settings, row["email"], kind, language, username=username, code=code)


async def _send_notice(settings, user_id: int, to: str, kind: str, lang: str | None) -> None:
    async with get_pool().connection() as conn:
        user = await users.get_by_id(conn, user_id)
        if user is None or not await _reserve(conn, settings, to, kind):
            return
        language = await _language(conn, user_id, lang)
    await _mail(settings, to, kind, language, username=user["username"])


async def _start_reset(settings, email: str, lang: str | None) -> None:
    async with get_pool().connection() as conn:
        user = await _resettable(conn, email)
        if user is None or not await _request(conn, user["id"], "reset", user["email"]):
            return
    await _send_code(settings, user["id"], "reset", lang)


async def _resettable(conn, email: str):
    """Only a PROVEN address may take over an account: nobody checked the others for
    typing errors."""
    cur = await conn.execute(
        "SELECT id, email FROM users WHERE lower(email) = lower(%s)"
        " AND email_verified_at IS NOT NULL AND status IN ('active', 'pending')"
        " ORDER BY id LIMIT 1",
        (email,),
    )
    return await cur.fetchone()


def _submit(job, *args) -> None:
    mailer.service().submit(partial(job, *args))


# --- sign-up -------------------------------------------------------------------


async def register(conn, settings, *, username: str, password: str, email: str | None,
                   captcha_token: str | None, lang: str | None) -> dict:
    """Create an ``unconfirmed`` account and send the code."""
    email = check_address(email)
    await require_budget(conn, settings, "signup")
    async with conn.transaction():
        row = await users.register(
            conn, username=username, password=password, email=None,
            captcha_token=captcha_token, settings=settings, status="unconfirmed",
        )
        await _request(conn, row["id"], "signup", email)
    _submit(_send_code, settings, row["id"], "signup", lang)
    return row


async def resend_signup(conn, settings, username: str, password: str,
                        lang: str | None) -> None:
    row = await users.check_credentials(conn, username, password)
    if row["status"] != "unconfirmed":
        return
    await require_budget(conn, settings, "signup")
    cur = await conn.execute(
        "SELECT email FROM email_codes WHERE user_id = %s AND purpose = 'signup'",
        (row["id"],),
    )
    waiting = await cur.fetchone()
    if waiting is None or not await _request(conn, row["id"], "signup", waiting["email"]):
        raise CodeCooldown("a code was requested moments ago")
    _submit(_send_code, settings, row["id"], "signup", lang)


async def confirm_signup(conn, settings, username: str, password: str, code: str,
                         *, auto_approve: bool) -> dict:
    """The user row after confirming: ``active``, or ``pending`` when an admin still
    has to approve. Confirming twice is harmless."""
    row = await users.check_credentials(conn, username, password)
    if row["status"] != "unconfirmed":
        return row
    email = await _redeem(conn, settings, row["id"], "signup", code)
    async with conn.transaction():
        await _claim_address(conn, email, row["id"])
        cur = await conn.execute(
            "UPDATE users SET email = %s, email_verified_at = now(), status = %s,"
            " approved_at = CASE WHEN %s THEN now() END, updated_at = now()"
            " WHERE id = %s RETURNING *",
            (email, "active" if auto_approve else "pending", auto_approve, row["id"]),
        )
        return await cur.fetchone()


async def _claim_address(conn, email: str, user_id: int) -> None:
    """The address must be free, whatever its upper and lower case. Telling the caller
    is fine here: they have just proven that the mailbox is theirs. For the same reason
    they win over an account that only claims it (from before addresses were checked)."""
    await conn.execute("SELECT pg_advisory_xact_lock(hashtext('dietapp.email'))")
    if await _other_owner(conn, email, user_id) is not None:
        raise users.DuplicateField("email")
    await conn.execute(
        "UPDATE users SET email = NULL, updated_at = now() WHERE lower(email) = lower(%s)"
        " AND id <> %s", (email, user_id),
    )


# --- password reset --------------------------------------------------------------


async def request_reset(conn, settings, email: str, lang: str | None) -> None:
    await require_budget(conn, settings, "reset")
    try:
        email = check_address(email)
    except EmailError:
        return  # cannot belong to anyone who could reset
    _submit(_start_reset, settings, email, lang)


async def confirm_reset(conn, settings, email: str, code: str, new_password: str) -> str:
    """Set the password and end EVERY way into the account; returns the username.

    Someone who resets may be locking an intruder out, and the intruder may have left
    a token behind. So JWTs (through session_epoch), personal access tokens and
    MCP/OAuth grants all go. An ordinary password change in Settings keeps them,
    because the user is signed in and can revoke each one.
    """
    users.check_password_strength(new_password)
    user = await _resettable(conn, email.strip())
    if user is None:
        raise InvalidCode("the code is wrong or no longer valid")
    if await _redeem(conn, settings, user["id"], "reset", code) != user["email"]:
        raise InvalidCode("the address has changed since")
    async with conn.transaction():
        await users.set_password(conn, user["id"], new_password)
        cur = await conn.execute(
            "UPDATE users SET session_epoch = session_epoch + 1 WHERE id = %s"
            " RETURNING username",
            (user["id"],),
        )
        username = (await cur.fetchone())["username"]
        for table in ("personal_access_tokens", "oauth_grants"):
            await conn.execute(
                f"UPDATE {table} SET revoked_at = now()"
                " WHERE user_id = %s AND revoked_at IS NULL",
                (user["id"],),
            )
        # An address change somebody started in the meantime.
        await conn.execute("DELETE FROM email_codes WHERE user_id = %s", (user["id"],))
    _submit(_send_notice, settings, user["id"], user["email"], "password_changed", None)
    return username


# --- adding or changing the address -----------------------------------------------


async def request_change(conn, settings, user_id: int, email: str, lang: str | None) -> None:
    """The caller has already re-authenticated."""
    email = check_address(email)
    await require_budget(conn, settings, "change")
    if not await _request(conn, user_id, "change", email):
        raise CodeCooldown("a code was requested moments ago")
    _submit(_send_code, settings, user_id, "change", lang)


async def confirm_change(conn, settings, user_id: int, code: str) -> dict:
    email = await _redeem(conn, settings, user_id, "change", code)
    async with conn.transaction():
        await _claim_address(conn, email, user_id)
        old = (await users.get_by_id(conn, user_id))["email"]
        cur = await conn.execute(
            "UPDATE users SET email = %s, email_verified_at = now(), updated_at = now()"
            " WHERE id = %s RETURNING *",
            (email, user_id),
        )
        row = await cur.fetchone()
        # A reset code that went to the old address must not outlive it.
        await conn.execute("DELETE FROM email_codes WHERE user_id = %s", (user_id,))
    if old and old.lower() != email.lower():
        _submit(_send_notice, settings, user_id, old, "email_changed", None)
    return row


# --- admin ---------------------------------------------------------------------


async def status(conn, settings) -> dict:
    service = mailer.service()

    def stamp(value):
        return value.isoformat(timespec="seconds") if value else None

    return {
        "state": service.state,
        "verification_required": settings.email_verification_required,
        "last_success_at": stamp(service.last_success_at),
        "last_failure_at": stamp(service.last_failure_at),
        "last_error": service.last_error,
        "sent_last_24h": await _sent_today(conn),
        "daily_max": settings.mail_daily_max,
    }


async def send_test(conn, settings, user_id: int, lang: str | None) -> None:
    """One attempt, awaited, to the admin's own address. Raises MailError."""
    await require_budget(conn, settings, "test")
    user = await users.get_by_id(conn, user_id)
    email = check_address(user["email"])
    if not await _reserve(conn, settings, email, "test"):
        raise MailLimitReached("too many mails to this address today")
    subject, text, body = mail_texts.render(
        "test", await _language(conn, user_id, lang), settings.public_base_url,
        username=user["username"],
    )
    await mailer.service().send(
        mailer.build_message(settings, email, subject, text, body), retries=False
    )


# --- housekeeping -----------------------------------------------------------------


async def cleanup(conn, settings) -> int:
    """Delete accounts nobody confirmed, so they hold no username, and rows that have
    served their purpose. Returns the number of accounts."""
    cur = await conn.execute(
        "DELETE FROM users WHERE status = 'unconfirmed'"
        " AND created_at < now() - make_interval(hours => %s)",
        (settings.unconfirmed_account_hours,),
    )
    await conn.execute(
        "DELETE FROM email_codes WHERE purpose <> 'signup'"  # those go with the account
        " AND requested_at < now() - interval '2 days'"
    )
    await conn.execute(
        "DELETE FROM mail_sends WHERE created_at < now() - interval '2 days'"
    )
    return cur.rowcount


async def _clean_forever(settings) -> None:
    while True:
        try:
            async with get_pool().connection() as conn:
                removed = await cleanup(conn, settings)
            if removed:
                log.warning("deleted unconfirmed accounts: %d", removed)
        except Exception as exc:
            log.error("cleanup failed (%s)", type(exc).__name__)
        await asyncio.sleep(CLEANUP_INTERVAL_SECONDS)


@asynccontextmanager
async def running(settings):
    """App-lifespan hook: the mail worker, and the hourly cleanup (which runs even
    with mail switched off). In-process, so no external scheduler is needed."""
    async with mailer.running(settings):
        cleaner = asyncio.create_task(_clean_forever(settings))
        try:
            yield
        finally:
            cleaner.cancel()
            await asyncio.gather(cleaner, return_exceptions=True)
