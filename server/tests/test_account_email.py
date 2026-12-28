"""Verified addresses, password reset and address changes, against a local SMTP server."""

import asyncio
import logging
import re
import time
from concurrent.futures import ThreadPoolExecutor

import psycopg
import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    create_user,
    login_headers,
    reset_db,
    set_user_field,
    sync_conn,
)
from fake_smtp import PASSWORD as SMTP_PASSWORD
from fake_smtp import USERNAME as SMTP_USERNAME
from fake_smtp import FakeSmtp, make_cert
from fastapi.testclient import TestClient
from pydantic import ValidationError

from app import account_email, mail_texts, mailer, runtime_flags
from app.config import Settings, get_settings
from app.main import app
from app.routers.admin import _invalidate_openapi_schema

API = "/api/v1"
PW = "first-pass-1"
NEW_PW = "second-pass-2"
ADA = "ada@example.com"


@pytest.fixture(scope="session")
def cert(tmp_path_factory):
    return make_cert(tmp_path_factory.mktemp("smtp"))


@pytest.fixture
def smtp(cert, monkeypatch):
    server, trust = cert
    monkeypatch.setenv("SSL_CERT_FILE", str(trust))
    fake = FakeSmtp(server)
    yield fake
    fake.close()


@pytest.fixture
def conf(monkeypatch, smtp):
    """Mail on, verification on, sign-up open with automatic approval."""
    settings = get_settings()

    def change(**values):
        for name, value in values.items():
            monkeypatch.setattr(settings, name, value)

    change(
        smtp_host="127.0.0.1", smtp_port=smtp.port, smtp_username=SMTP_USERNAME,
        smtp_password=type(settings.smtp_password)(SMTP_PASSWORD),
        mail_from_address="app@mail.example.com", public_base_url="https://diet.example.com",
        email_verification_required=True, login_rate_limit_max=1000,
        login_fail_throttle_max=1000, mail_per_ip_max=1000, register_per_ip_max=1000,
        register_daily_max=1000,
    )
    monkeypatch.setattr(mailer, "RETRY_DELAYS_SECONDS", (0, 0))
    return change


@pytest.fixture
def mail(conf, client, monkeypatch):
    monkeypatch.setitem(runtime_flags._overrides, runtime_flags.REGISTRATION_ENABLED, True)
    monkeypatch.setitem(
        runtime_flags._overrides, runtime_flags.REGISTRATION_AUTO_APPROVE, True
    )
    sql("DELETE FROM mail_sends")  # belongs to no user, so reset_db leaves it
    yield client
    _invalidate_openapi_schema(app)


def post(client, path, body, headers=None, status=None):
    r = client.post(API + path, json=body, headers=headers)
    if status is not None:
        assert r.status_code == status, r.text
    return r


def error(r):
    return r.status_code, r.json()["error"]["code"]


def signup(client, name="ada", email=ADA, **extra):
    return post(client, "/register", {
        "username": name, "password": PW, "email": email, "email_code": True, **extra})


def code_in(message):
    return re.search(r"^(\d{6})\r?$", message.get_body(("plain",)).get_content(), re.M)[1]


def confirm(client, code, name="ada"):
    return post(client, "/registration/confirm",
                {"username": name, "password": PW, "code": code})


def sql(query, *args):
    with sync_conn() as conn:
        cur = conn.execute(query, args)
        return cur.fetchall() if cur.description else cur.rowcount


def skip_cooldown():
    sql("UPDATE email_codes SET requested_at = requested_at - interval '2 minutes'")


def settle():
    """Until the mail worker has finished everything submitted so far."""
    queue = mailer.service()._queue
    until = time.monotonic() + 8
    while queue._unfinished_tasks and time.monotonic() < until:
        time.sleep(0.01)
    assert not queue._unfinished_tasks


def verified(name, email):
    uid = create_user(name, PW, email=email)
    sql("UPDATE users SET email_verified_at = now() WHERE id = %s", uid)
    return uid


def wrong(code):
    return f"{(int(code) + 1) % 10**6:06d}"


# --- settings -------------------------------------------------------------------


GOOD = {
    "smtp_host": "smtp.example.com", "smtp_username": "u", "smtp_password": "hunter2-secret",
    "mail_from_address": "app@example.com", "public_base_url": "https://diet.example.com/",
}


def _settings(**values):
    return Settings(_env_file=None, jwt_secret="x" * 40, admin_password="y" * 12,
                    database_url="postgresql://x/y", **values)


def test_mail_is_off_by_default():
    settings = _settings()
    assert not settings.mail_enabled and not settings.email_verification_required


@pytest.mark.parametrize("change,problem", [
    ({"smtp_host": ""}, "SMTP_HOST"),
    ({"smtp_password": ""}, "SMTP_PASSWORD"),
    ({"mail_from_address": ""}, "MAIL_FROM_ADDRESS"),
    ({"mail_from_address": "a@b.example\nBcc: x@y.example"}, "MAIL_FROM_ADDRESS"),
    ({"mail_from_name": "a\nBcc: b"}, "MAIL_FROM_NAME"),
    ({"public_base_url": ""}, "PUBLIC_BASE_URL"),
    ({"public_base_url": "http://diet.example.com"}, "PUBLIC_BASE_URL"),
    ({"public_base_url": "https://diet.example.com/app"}, "PUBLIC_BASE_URL"),
])
def test_incomplete_mail_settings_stop_the_start(change, problem):
    assert _settings(**GOOD).public_base_url == "https://diet.example.com"
    with pytest.raises(ValidationError) as caught:
        _settings(**{**GOOD, **change}, email_verification_required=True)
    assert problem in str(caught.value)
    assert "hunter2-secret" not in str(caught.value)


def test_verification_without_smtp_stops_the_start():
    with pytest.raises(ValidationError, match="SMTP_HOST is empty"):
        _settings(email_verification_required=True)


# --- delivery -------------------------------------------------------------------


def _deliver(settings):
    mailer.deliver(settings, mailer.build_message(
        settings, ADA, "Żółć", "plain ąę", "<p>html ąę</p>"))


@pytest.mark.parametrize("implicit", [False, True])
def test_both_kinds_of_tls(cert, conf, implicit):
    fake = FakeSmtp(cert[0], implicit=implicit)
    try:
        conf(smtp_port=fake.port, smtp_tls="implicit" if implicit else "starttls")
        _deliver(get_settings())
    finally:
        fake.close()
    message = fake.messages[0]
    assert fake.auth_was_encrypted == [True]
    assert message["To"] == ADA and message["Subject"] == "Żółć"
    assert message["From"] == "Diet Tracker <app@mail.example.com>"
    assert message["Message-ID"].endswith("@mail.example.com>")


@pytest.mark.parametrize("implicit", [False, True])
def test_an_untrusted_certificate_is_refused(cert, conf, monkeypatch, implicit):
    monkeypatch.delenv("SSL_CERT_FILE")
    fake = FakeSmtp(cert[0], implicit=implicit)
    try:
        conf(smtp_port=fake.port, smtp_tls="implicit" if implicit else "starttls")
        with pytest.raises(mailer.MailError, match="certificate") as caught:
            _deliver(get_settings())
    finally:
        fake.close()
    assert not caught.value.retry and fake.auth_was_encrypted == []


def test_a_certificate_for_another_name_is_refused(smtp, conf):
    conf(smtp_host="localhost")
    with pytest.raises(mailer.MailError, match="certificate"):
        _deliver(get_settings())


def test_the_password_is_never_sent_without_tls(smtp, conf):
    smtp.offer_tls = False
    with pytest.raises(mailer.MailError, match="does not support TLS"):
        _deliver(get_settings())
    assert smtp.auth_was_encrypted == [] and smtp.messages == []


def test_temporary_errors_are_retried_a_few_times_only(smtp, mail):
    smtp.data_replies = ["451 later", "451 later"]
    signup(mail)
    smtp.wait(1)
    assert smtp.connections == 3
    settle()
    assert mailer.service().state == "ok"

    smtp.data_replies = ["451 later"] * 9
    signup(mail, "bob", "bob@example.com")
    settle()
    assert smtp.connections == 6 and mailer.service().state == "failing"

    smtp.data_replies = ["554 no"]
    signup(mail, "cid", "cid@example.com")
    settle()
    assert smtp.connections == 7  # permanent: once


def test_a_refused_recipient_does_not_mean_mail_is_broken(smtp, mail):
    smtp.rcpt_reply = "550 no such user"
    signup(mail)
    settle()
    assert mailer.service().state == "unknown" and smtp.connections == 1


def test_a_slow_mail_server_does_not_hold_up_requests(smtp, mail):
    smtp.delay = 1.5
    started = time.monotonic()
    assert signup(mail).status_code == 201
    assert mail.get("/healthz").status_code == 200
    assert time.monotonic() - started < 1.2
    smtp.wait(1)


def test_a_full_queue_is_reported_not_raised(conf):
    async def scenario():
        service = mailer.MailService(get_settings())
        for _ in range(mailer.QUEUE_MAX + 1):
            service.submit(lambda: None)
        return service.state

    assert asyncio.run(scenario()) == "failing"


# --- sign-up --------------------------------------------------------------------


def test_signup_needs_the_code_before_anything_works(smtp, mail):
    status = mail.get(API + "/registration/status").json()
    assert status["email_verification"] and status["password_reset"]
    r = signup(mail)
    assert r.status_code == 201
    assert r.json()["status"] == "unconfirmed" and r.json()["email"] is None

    login = {"username": "ada", "password": PW}
    assert error(post(mail, "/login", login)) == (403, "email_unconfirmed")
    message = smtp.wait(1)[0]
    assert message["To"] == ADA and code_in(message) in message["Subject"]

    assert error(confirm(mail, wrong(code_in(message)))) == (400, "invalid_code")
    done = confirm(mail, code_in(message)).json()
    assert done["status"] == "active" and done["session"]["user"]["email"] == ADA
    headers = {"Authorization": "Bearer " + done["session"]["access_token"]}
    me = mail.get(API + "/me", headers=headers).json()
    assert me["email_verified"] is True
    post(mail, "/login", login, status=200)
    assert sql("SELECT * FROM email_codes") == []


def test_with_manual_approval_only_confirmed_accounts_reach_the_admin(smtp, mail, monkeypatch):
    monkeypatch.setitem(
        runtime_flags._overrides, runtime_flags.REGISTRATION_AUTO_APPROVE, False)
    uid = signup(mail).json()["id"]
    admin = login_headers(mail, ADMIN_USER, ADMIN_PASSWORD)
    assert post(mail, f"/admin/users/{uid}/approve", {}, admin).status_code == 409
    done = confirm(mail, code_in(smtp.wait(1)[0])).json()
    assert done == {"status": "pending", "session": None}
    assert error(post(mail, "/login", {"username": "ada", "password": PW})) == (
        403, "account_pending")
    post(mail, f"/admin/users/{uid}/approve", {}, admin, 200)
    post(mail, "/login", {"username": "ada", "password": PW}, status=200)


def test_input_and_old_apps(smtp, mail):
    r = post(mail, "/register", {"username": "old", "password": PW, "email": ADA})
    assert error(r) == (403, "update_required") and "web version" in r.json()["error"]["message"]
    assert error(signup(mail, email=None)) == (422, "email_required")
    for bad in ("a@b.example,c@d.example", "a b@c.example", "a@b..example", '"x y"@z.example'):
        assert signup(mail, email=bad).status_code == 422, bad
    assert sql("SELECT 1 FROM users WHERE username <> %s", ADMIN_USER) == []
    settle()
    assert smtp.messages == []


def test_a_known_address_gets_the_same_answer_and_its_owner_a_notice(smtp, mail):
    verified("owner", "Ada@Example.com")
    taken, free = signup(mail, "thief"), signup(mail, "fresh", "new@example.com")
    ignore = ("id", "username", "created_at")
    assert taken.status_code == free.status_code == 201
    assert {k: v for k, v in taken.json().items() if k not in ignore} == {
        k: v for k, v in free.json().items() if k not in ignore}

    notice = next(m for m in smtp.wait(2) if m["To"] == ADA)
    text = notice.get_body(("plain",)).get_content()
    assert "owner" in text and "thief" not in text and not re.search(r"\d{6}", text)
    # From here on the two still look the same.
    assert error(confirm(mail, "123456", "thief")) == error(confirm(mail, "123456", "fresh"))
    assert sql("SELECT email FROM users WHERE username = 'owner'")[0]["email"] == "Ada@Example.com"
    skip_cooldown()
    for name in ("thief", "fresh"):
        post(mail, "/registration/resend", {"username": name, "password": PW}, status=202)


def test_an_unproven_claim_blocks_nobody(smtp, mail):
    create_user("legacy", PW, email="ADA@example.com")
    signup(mail)
    assert confirm(mail, code_in(smtp.wait(1)[0])).json()["status"] == "active"
    rows = sql("SELECT username, email FROM users WHERE lower(email) = %s", ADA)
    assert [(r["username"], r["email"]) for r in rows] == [("ada", ADA)]


def test_two_signups_for_one_address_first_proof_wins(smtp, mail):
    signup(mail, "one")
    signup(mail, "two")
    codes = [code_in(m) for m in smtp.wait(2)]
    assert confirm(mail, codes[0], "one").status_code == 200
    assert error(confirm(mail, codes[1], "two")) == (409, "conflict")


def test_resend(smtp, mail):
    signup(mail)
    first = code_in(smtp.wait(1)[0])
    body = {"username": "ada", "password": PW}
    r = post(mail, "/registration/resend", body)
    assert error(r) == (429, "code_cooldown") and r.headers["retry-after"] == "60"
    assert error(post(mail, "/registration/resend", {**body, "password": "nope"}))[0] == 401
    skip_cooldown()
    post(mail, "/registration/resend", body, status=202)
    second = code_in(smtp.wait(2)[1])
    if first != second:
        assert error(confirm(mail, first)) == (400, "invalid_code")
    assert confirm(mail, second).status_code == 200
    post(mail, "/registration/resend", body, status=202)  # already confirmed: nothing to do
    settle()
    assert len(smtp.messages) == 2


# --- codes ----------------------------------------------------------------------


def test_only_a_keyed_hash_is_stored(smtp, mail):
    signup(mail)
    code = code_in(smtp.wait(1)[0])
    row = sql("SELECT code_hash FROM email_codes")[0]
    assert code not in row["code_hash"] and len(row["code_hash"]) == 64
    assert ADA not in str(sql("SELECT * FROM mail_sends"))


def test_codes_expire_and_run_out_of_attempts(smtp, mail):
    signup(mail)
    code = code_in(smtp.wait(1)[0])
    sql("UPDATE email_codes SET expires_at = now() - interval '1 second'")
    assert error(confirm(mail, code)) == (400, "invalid_code")
    sql("UPDATE email_codes SET expires_at = now() + interval '1 minute'")
    for _ in range(account_email.MAX_ATTEMPTS):
        assert error(confirm(mail, wrong(code))) == (400, "invalid_code")
    assert error(confirm(mail, code)) == (400, "invalid_code")


def test_parallel_guesses_do_not_get_extra_attempts(smtp, mail):
    signup(mail)
    code = code_in(smtp.wait(1)[0])
    with ThreadPoolExecutor(12) as pool:
        list(pool.map(lambda _: confirm(mail, wrong(code)), range(12)))
    assert sql("SELECT attempts FROM email_codes")[0]["attempts"] == account_email.MAX_ATTEMPTS


# --- caps -----------------------------------------------------------------------


def test_daily_cap_keeps_room_for_resets(smtp, mail, conf):
    conf(mail_daily_max=3)
    verified("owner", "owner@example.com")
    signup(mail, "one", "one@example.com")
    signup(mail, "two", "two@example.com")
    smtp.wait(2)
    assert error(signup(mail, "three", "3@example.com")) == (429, "mail_limit_reached")
    # The same answer for a known address: the budget says nothing about it.
    assert error(signup(mail, "four", "owner@example.com")) == (429, "mail_limit_reached")
    post(mail, "/password-reset", {"email": "owner@example.com"}, status=202)
    smtp.wait(3)
    assert error(post(mail, "/password-reset", {"email": "x@example.com"})) == (
        429, "mail_limit_reached")


def test_cap_per_address_is_silent_and_never_blocks_a_warning(smtp, mail, conf):
    conf(mail_per_address_max=2)
    verified("ada", ADA)
    for _ in range(4):
        post(mail, "/password-reset", {"email": ADA}, status=202)
        settle()
        skip_cooldown()
    assert len(smtp.messages) == 2
    # The code of the last mail was replaced by a request that sent nothing.
    sql("DELETE FROM mail_sends")
    post(mail, "/password-reset", {"email": ADA}, status=202)
    code = code_in(smtp.wait(3)[2])
    conf(mail_per_address_max=1)
    post(mail, "/password-reset/confirm",
         {"email": ADA, "code": code, "new_password": NEW_PW}, status=200)
    assert "was changed" in smtp.wait(4)[3]["Subject"]


def test_cap_per_client(smtp, mail, conf):
    conf(mail_per_ip_max=2)
    body = {"email": "nobody@example.com"}
    here, there = (TestClient(app, client=(ip, 1)) for ip in ("203.0.113.1", "203.0.113.2"))
    assert [post(here, "/password-reset", body).status_code for _ in range(3)] == [202, 202, 429]
    post(there, "/password-reset", body, status=202)


# --- password reset ---------------------------------------------------------------


def _reset_code(client, smtp, email=ADA):
    count = len(smtp.messages)
    post(client, "/password-reset", {"email": email}, status=202)
    return code_in(smtp.wait(count + 1)[-1])


def test_reset_ends_every_way_in(smtp, mail):
    uid = verified("ada", ADA)
    jwt = login_headers(mail, "ada", PW)
    pat = post(mail, "/me/tokens", {"name": "script", "current_password": PW}, jwt, 201).json()
    pat = {"Authorization": "Bearer " + pat["token"]}
    sql("INSERT INTO oauth_grants (user_id, client_id, scopes, resource, expires_at)"
        " VALUES (%s, 'c', 'mcp', 'r', now() + interval '1 day')", uid)
    other = login_headers(mail, ADMIN_USER, ADMIN_PASSWORD)
    assert mail.get(API + "/me", headers=pat).status_code == 200

    code = _reset_code(mail, smtp, "ADA@example.com")
    body = {"email": ADA, "code": code, "new_password": NEW_PW}
    assert error(post(mail, "/password-reset/confirm", {**body, "new_password": "short"})) == (
        400, "weak_password")  # does not use up the code
    assert post(mail, "/password-reset/confirm", body, status=200).json() == {"username": "ada"}
    assert error(post(mail, "/password-reset/confirm", body)) == (400, "invalid_code")

    for headers in (jwt, pat):
        assert mail.get(API + "/me", headers=headers).status_code == 401
    assert sql("SELECT 1 FROM oauth_grants WHERE revoked_at IS NULL") == []
    assert mail.get(API + "/me", headers=other).status_code == 200
    assert post(mail, "/login", {"username": "ada", "password": PW}).status_code == 401
    fresh = login_headers(mail, "ada", NEW_PW)
    assert mail.get(API + "/me", headers=fresh).status_code == 200
    assert "password was changed" in smtp.wait(2)[1]["Subject"]


@pytest.mark.parametrize("email,status,proven", [
    ("nobody@example.com", None, False),
    (ADA, "active", False),  # never proven: may be a typing error
    (ADA, "suspended", True),
])
def test_reset_never_says_who_is_registered(smtp, mail, email, status, proven):
    if status:
        create_user("ada", PW, email=ADA, status=status)
        if proven:
            sql("UPDATE users SET email_verified_at = now() WHERE username = 'ada'")
    verified("known", "known@example.com")
    answers = [post(mail, "/password-reset", {"email": e}) for e in (email, "known@example.com")]
    assert [(r.status_code, r.json()) for r in answers] == [(202, {})] * 2
    smtp.wait(1)  # the known one only
    body = {"code": "000000", "new_password": NEW_PW}
    assert error(post(mail, "/password-reset/confirm", {**body, "email": email})) == error(
        post(mail, "/password-reset/confirm", {**body, "email": "known@example.com"}))


def test_a_repeated_reset_request_looks_the_same(smtp, mail):
    verified("ada", ADA)
    code = _reset_code(mail, smtp)
    post(mail, "/password-reset", {"email": ADA}, status=202)
    settle()
    assert len(smtp.messages) == 1
    post(mail, "/password-reset/confirm",
         {"email": ADA, "code": code, "new_password": NEW_PW}, status=200)


# --- address in Settings -----------------------------------------------------------


def test_an_existing_account_adds_an_address(smtp, mail):
    create_user("ada", PW)
    me = login_headers(mail, "ada", PW)
    assert mail.get(API + "/me", headers=me).json()["email_verified"] is False
    body = {"email": ADA, "current_password": PW}
    assert error(post(mail, "/me/email", {**body, "current_password": "x"}, me)) == (
        403, "bad_current_password")
    post(mail, "/me/email", body, me, 202)
    assert mail.get(API + "/me", headers=me).json()["email"] is None  # not before the proof
    code = code_in(smtp.wait(1)[0])
    assert error(post(mail, "/me/email/confirm", {"code": wrong(code)}, me)) == (
        400, "invalid_code")
    done = post(mail, "/me/email/confirm", {"code": code}, me, 200).json()
    assert done["email"] == ADA and done["email_verified"] is True
    settle()
    assert len(smtp.messages) == 1  # there was no old address to tell


def test_changing_the_address_tells_the_old_one(smtp, mail):
    verified("ada", ADA)
    me = login_headers(mail, "ada", PW)
    reset = _reset_code(mail, smtp)
    post(mail, "/me/email", {"email": "new@example.com", "current_password": PW}, me, 202)
    message = smtp.wait(2)[1]
    assert message["To"] == "new@example.com"
    post(mail, "/me/email/confirm", {"code": code_in(message)}, me, 200)
    notice = smtp.wait(3)[2]
    assert notice["To"] == ADA and "address was changed" in notice["Subject"]
    assert "new@example.com" not in notice.as_string()
    # The code sent to the old mailbox is worthless now.
    r = post(mail, "/password-reset/confirm",
             {"email": ADA, "code": reset, "new_password": NEW_PW})
    assert error(r) == (400, "invalid_code")


def test_changing_to_a_taken_address_reveals_nothing(smtp, mail):
    verified("owner", ADA)
    verified("thief", "thief@example.com")
    me = login_headers(mail, "thief", PW)
    post(mail, "/me/email", {"email": ADA, "current_password": PW}, me, 202)
    notice = smtp.wait(1)[0]
    assert notice["To"] == ADA and "already have" in notice["Subject"]
    assert error(post(mail, "/me/email/confirm", {"code": "123456"}, me)) == (
        400, "invalid_code")


def test_without_mail_the_flows_say_so(client, auth):
    body = {"email": ADA, "current_password": ADMIN_PASSWORD}
    assert error(post(client, "/me/email", body, auth)) == (503, "mail_disabled")
    assert error(post(client, "/password-reset", {"email": ADA})) == (503, "mail_disabled")


# --- texts ----------------------------------------------------------------------


def test_language_of_the_mail(smtp, mail):
    signup(mail, "ada", language="pl-PL")
    assert "Twój kod" in smtp.wait(1)[0]["Subject"]
    signup(mail, "bob", "bob@example.com", language="de")
    assert "Your" in smtp.wait(2)[1]["Subject"]
    uid = verified("cid", "cid@example.com")
    sql("UPDATE user_settings SET preferences = '{\"language\": \"pl\"}' WHERE user_id = %s", uid)
    post(mail, "/password-reset", {"email": "cid@example.com", "language": "en"}, status=202)
    assert "zmiany hasła" in smtp.wait(3)[2]["Subject"]


@pytest.mark.parametrize("lang", mail_texts.LANGUAGES)
@pytest.mark.parametrize("kind", mail_texts._TEXTS)
def test_every_text_renders_without_remote_content(kind, lang):
    subject, text, html = mail_texts.render(
        kind, lang, "https://diet.example.com", username="a<b>&c", code="123456", minutes=15)
    assert "{" not in subject + text
    assert "a&lt;b&gt;&amp;c" in html and "a<b>" not in html
    assert not re.search(r"<img|<script|<link|src=|url\(", html)
    assert re.findall(r'https?://[^"<\s]+', html) == ["https://diet.example.com/privacy"] * 2
    assert ("123456" in text) == (kind in ("signup", "reset", "change"))


# --- admin, logs, housekeeping -----------------------------------------------------


def test_admin_sees_failures_and_can_send_a_test(smtp, mail):
    admin = login_headers(mail, ADMIN_USER, ADMIN_PASSWORD)
    state = mail.get(API + "/admin/mail", headers=admin).json()
    assert state["state"] == "unknown" and state["sent_last_24h"] == 0
    assert error(post(mail, "/admin/mail/test", {}, admin)) == (422, "email_required")

    set_user_field(ADMIN_USER, email="root@example.com")
    smtp.data_replies = ["554 rejected root@example.com"]
    r = post(mail, "/admin/mail/test", {}, admin)
    assert error(r) == (502, "mail_failed") and "root@" not in r.text and "554" in r.text
    state = mail.get(API + "/admin/mail", headers=admin).json()
    assert state["state"] == "failing" and "554" in state["last_error"]

    assert post(mail, "/admin/mail/test", {}, admin, 200).json()["state"] == "ok"
    assert smtp.messages[0]["To"] == "root@example.com"
    create_user("joe", PW)
    joe = login_headers(mail, "joe", PW)
    assert mail.get(API + "/admin/mail", headers=joe).status_code == 403
    assert post(mail, "/admin/mail/test", {}, joe).status_code == 403


def test_mail_state_off(client, auth):
    assert client.get(API + "/admin/mail", headers=auth).json()["state"] == "off"
    assert error(post(client, "/admin/mail/test", {}, auth)) == (503, "mail_disabled")


def test_logs_name_no_address_and_no_code(smtp, mail, caplog):
    caplog.set_level(logging.DEBUG)
    smtp.data_replies = ["250 ok", "554 no ada@example.com"]
    signup(mail)
    code = code_in(smtp.wait(1)[0])
    skip_cooldown()
    post(mail, "/registration/resend", {"username": "ada", "password": PW}, status=202)
    settle()
    assert "mail failed: SMTP error 554" in caplog.text
    for secret in (ADA, code, SMTP_PASSWORD, PW):
        assert secret not in caplog.text


def test_unconfirmed_accounts_disappear(smtp, mail):
    signup(mail, "late", "late@example.com")
    signup(mail, "soon", "soon@example.com")
    verified("real", "real@example.com")
    sql("UPDATE users SET created_at = now() - interval '25 hours' WHERE username IN"
        " ('late', 'real')")
    sql("INSERT INTO mail_sends (address_hash, kind, created_at)"
        " VALUES ('x', 'reset', now() - interval '3 days')")

    async def run():
        from psycopg.rows import dict_row

        settings = get_settings()
        async with await psycopg.AsyncConnection.connect(
            settings.database_url, autocommit=True, row_factory=dict_row,
            options=f"-c search_path={settings.db_schema}",
        ) as conn:
            return await account_email.cleanup(conn, settings)

    settle()
    assert asyncio.run(run()) == 1
    names = {r["username"] for r in sql("SELECT username FROM users")}
    assert names == {ADMIN_USER, "soon", "real"}
    assert sql("SELECT 1 FROM mail_sends WHERE address_hash = 'x'") == []
    assert signup(mail, "late", "late@example.com").status_code == 201  # the name is free


def test_the_cleanup_runs_by_itself_even_without_mail():
    reset_db()
    create_user("ghost", PW, status="unconfirmed")
    sql("UPDATE users SET created_at = now() - interval '2 days' WHERE username = 'ghost'")
    with TestClient(app):  # every start runs it at once
        until = time.monotonic() + 8
        while sql("SELECT 1 FROM users WHERE username = 'ghost'") and time.monotonic() < until:
            time.sleep(0.05)
    assert sql("SELECT 1 FROM users WHERE username = 'ghost'") == []
