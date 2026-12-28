"""Outgoing mail over SMTP. Standard library only, any provider.

One worker takes jobs from a queue, so a request never waits for a mail server and
a slow one never blocks the event loop: the blocking smtplib call runs in a thread
with a timeout. TLS is mandatory and the certificate is always verified; there is no
setting to turn either off.

Logs and the status carry an error class and an SMTP code, never an address, a code,
a subject or a server's reply text (which often quotes the address).
"""

import asyncio
import logging
import smtplib
import ssl
from collections.abc import Awaitable, Callable
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from email.headerregistry import Address
from email.message import EmailMessage
from email.utils import format_datetime, make_msgid

log = logging.getLogger("dietapp.mail")

SMTP_TIMEOUT_SECONDS = 15
RETRY_DELAYS_SECONDS = (2, 10)
QUEUE_MAX = 200


class MailError(Exception):
    """A failed delivery. ``reason`` is safe to show and log."""

    def __init__(self, reason: str, *, retry: bool, ours: bool = True):
        super().__init__(reason)
        self.reason = reason
        self.retry = retry
        # False when only this recipient was refused: the setup itself works.
        self.ours = ours


def build_message(settings, to: str, subject: str, text: str, html: str) -> EmailMessage:
    message = EmailMessage()
    message["Subject"] = subject
    message["From"] = Address(settings.mail_from_name, addr_spec=settings.mail_from_address)
    message["To"] = Address(addr_spec=to)
    message["Date"] = format_datetime(datetime.now(timezone.utc))
    message["Message-ID"] = make_msgid(domain=settings.mail_from_address.rpartition("@")[2])
    # Keeps out-of-office replies away.
    message["Auto-Submitted"] = "auto-generated"
    message.set_content(text)
    message.add_alternative(html, subtype="html")
    return message


def _classify(exc: Exception) -> MailError:
    name = type(exc).__name__
    if isinstance(exc, smtplib.SMTPRecipientsRefused):
        codes = [reply[0] for reply in exc.recipients.values()]
        temporary = all(400 <= code < 500 for code in codes)
        return MailError(f"recipient refused ({codes[0] if codes else '?'})",
                         retry=temporary, ours=False)
    if isinstance(exc, smtplib.SMTPAuthenticationError):
        return MailError(f"SMTP sign-in refused ({exc.smtp_code})", retry=False)
    if isinstance(exc, smtplib.SMTPResponseException):
        return MailError(f"SMTP error {exc.smtp_code}", retry=400 <= exc.smtp_code < 500)
    if isinstance(exc, ssl.SSLCertVerificationError):
        return MailError("the mail server's certificate is not trusted", retry=False)
    if isinstance(exc, smtplib.SMTPNotSupportedError):
        return MailError("the mail server does not support TLS or sign-in", retry=False)
    if isinstance(exc, (OSError, smtplib.SMTPException)):
        return MailError(f"cannot reach the mail server ({name})", retry=True)
    return MailError(f"unexpected error ({name})", retry=False)


def deliver(settings, message: EmailMessage) -> None:
    """Blocking. Raises MailError."""
    context = ssl.create_default_context()
    try:
        if settings.smtp_tls == "implicit":
            server = smtplib.SMTP_SSL(settings.smtp_host, settings.smtp_port,
                                      timeout=SMTP_TIMEOUT_SECONDS, context=context)
        else:
            server = smtplib.SMTP(settings.smtp_host, settings.smtp_port,
                                  timeout=SMTP_TIMEOUT_SECONDS)
        with server:
            if settings.smtp_tls != "implicit":
                server.starttls(context=context)  # raises when it is not offered
            if settings.smtp_username:
                server.login(settings.smtp_username,
                             settings.smtp_password.get_secret_value())
            server.send_message(message)
    except Exception as exc:
        # `from None`: a chained smtplib error would put its reply text in the log.
        raise _classify(exc) from None


class MailService:
    def __init__(self, settings):
        self.settings = settings
        self._queue: asyncio.Queue = asyncio.Queue(QUEUE_MAX)
        self.last_success_at: datetime | None = None
        self.last_failure_at: datetime | None = None
        self.last_error: str | None = None

    @property
    def state(self) -> str:
        """off | unknown (nothing sent since the start) | ok | failing."""
        if not self.settings.mail_enabled:
            return "off"
        if self.last_error is not None:
            return "failing"
        return "ok" if self.last_success_at else "unknown"

    def submit(self, job: Callable[[], Awaitable[None]]) -> None:
        """Run ``job`` soon, after the ones before it. Never blocks or raises."""
        try:
            self._queue.put_nowait(job)
        except asyncio.QueueFull:
            self._failed("the mail queue is full")

    def _failed(self, reason: str) -> None:
        self.last_failure_at = datetime.now(timezone.utc)
        self.last_error = reason
        log.error("mail failed: %s", reason)

    async def send(self, message: EmailMessage, *, retries: bool = True) -> None:
        """Deliver now, off the event loop. Raises MailError once it gives up."""
        delays = RETRY_DELAYS_SECONDS if retries else ()
        for attempt in range(len(delays) + 1):
            try:
                await asyncio.to_thread(deliver, self.settings, message)
            except MailError as exc:
                if exc.retry and attempt < len(delays):
                    await asyncio.sleep(delays[attempt])
                    continue
                if exc.ours:
                    self._failed(exc.reason)
                else:
                    log.warning("mail not delivered: %s", exc.reason)
                raise
            self.last_success_at = datetime.now(timezone.utc)
            self.last_error = None
            return

    async def work(self) -> None:
        while True:
            job = await self._queue.get()
            try:
                await job()
            except MailError:
                pass  # already recorded by send()
            except Exception as exc:
                # The type only: a database error can quote the row.
                self._failed(f"mail job failed ({type(exc).__name__})")
            finally:
                self._queue.task_done()


_service: MailService | None = None


def service() -> MailService:
    if _service is None:
        raise RuntimeError("the mail service is not running")
    return _service


@asynccontextmanager
async def running(settings):
    """App-lifespan hook. Unsent mail is dropped at shutdown; every flow that
    needs one has a "send again"."""
    global _service
    _service = MailService(settings)
    worker = asyncio.create_task(_service.work())
    try:
        yield _service
    finally:
        worker.cancel()
        await asyncio.gather(worker, return_exceptions=True)
        _service = None
