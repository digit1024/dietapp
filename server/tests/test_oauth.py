"""The OAuth 2.1 server in front of /mcp (app/oauth.py, app/routers/oauth.py)."""

import asyncio
import hashlib
import json

import httpx
import pytest
from conftest import (
    ADMIN_PASSWORD,
    ADMIN_USER,
    DEFAULT_USER_PASSWORD,
    create_user,
    set_user_field,
    sync_conn,
)
from mcp_support import (
    BASE,
    CALLBACK,
    RESOURCE,
    authorize,
    call,
    connect,
    consent_form,
    exchange,
    get_code,
    mcp_client,
    parallel,
    pkce,
    query_of,
    refresh,
    register,
    rpc,
    submit,
)
from pydantic import ValidationError

from app import cimd, tokens
from app.config import Settings
from app.oauth import Provider

CC_DOC = "https://claude.ai/oauth/claude-code-client-metadata"


@pytest.fixture
def mcp(monkeypatch):
    with mcp_client(monkeypatch) as client:
        yield client


def works(client, token) -> bool:
    r = rpc(client, token, "tools/list")
    assert r.status_code in (200, 401), r.text
    return r.status_code == 200


# --- discovery ----------------------------------------------------------------


def test_discovery_chain(mcp):
    r = mcp.post("/mcp", json={}, headers={"Host": "evil.example"})
    assert r.status_code == 401
    challenge = r.headers["www-authenticate"]
    url = f"{BASE}/.well-known/oauth-protected-resource/mcp"
    assert f'resource_metadata="{url}"' in challenge and 'scope="mcp"' in challenge

    prm = mcp.get(url, headers={"Host": "evil.example"}).json()
    assert prm["resource"] == RESOURCE  # never from the Host header
    assert prm["authorization_servers"] == [BASE]
    assert mcp.get("/.well-known/oauth-protected-resource").json() == prm

    meta = mcp.get("/.well-known/oauth-authorization-server").json()
    assert meta["issuer"] == BASE
    assert meta["code_challenge_methods_supported"] == ["S256"]
    assert meta["token_endpoint_auth_methods_supported"] == ["none"]
    assert meta["client_id_metadata_document_supported"] is True
    assert "offline_access" in meta["scopes_supported"]
    for key in ("authorization_endpoint", "token_endpoint",
                "registration_endpoint", "revocation_endpoint"):
        assert meta[key].startswith(f"{BASE}/oauth/")
    # other probes are 404, never the SPA's index.html
    assert mcp.get("/.well-known/openid-configuration").status_code == 404


def test_disabled_mode_adds_nothing(client):
    assert not any(
        getattr(route, "path", "").startswith(("/mcp", "/oauth", "/.well-known"))
        for route in client.app.routes
    )
    for path in ("/mcp", "/oauth/token", "/oauth/register"):
        r = client.post(path, json={})
        assert r.status_code in (404, 405), (path, r.status_code)
    r = client.get("/.well-known/oauth-authorization-server")
    assert "issuer" not in r.text


@pytest.mark.parametrize("url", [
    "", "http://diet.example.com", "https://diet.example.com/base",
    "https://user@diet.example.com", "https://diet.example.com/?a=1",
])
def test_enabled_requires_a_clean_public_origin(url):
    with pytest.raises(ValidationError):
        Settings(mcp_enabled=True, mcp_public_url=url)
    Settings(mcp_enabled=False, mcp_public_url=url)


# --- the flow -----------------------------------------------------------------


def test_full_flow(mcp):
    reg = register(mcp, client_name="Claude <b>x</b>")
    assert reg.status_code == 201, reg.text
    client_id = reg.json()["client_id"]
    assert "client_secret" not in reg.json()

    verifier, challenge = pkce()
    r = authorize(mcp, client_id, challenge)
    assert r.status_code == 302
    page, fields = consent_form(mcp, r.headers["location"])
    assert "claude.ai" in page.text and "Claude &lt;b&gt;x" in page.text
    csp = page.headers["content-security-policy"]
    assert "default-src 'none'" in csp and "frame-ancestors 'none'" in csp
    assert "form-action 'self' https://claude.ai;" in csp
    assert page.headers["x-frame-options"] == "DENY"
    cookie = page.headers["set-cookie"].lower()
    assert "httponly" in cookie and "secure" in cookie and "samesite=lax" in cookie

    done = submit(mcp, fields)
    assert done.status_code == 303
    location = done.headers["location"]
    assert location.startswith(CALLBACK + "?")
    assert query_of(location)["state"] == "st-1"
    assert query_of(location)["iss"] == BASE

    token = exchange(mcp, client_id, query_of(location)["code"], verifier)
    assert token.status_code == 200, token.text
    body = token.json()
    assert body["token_type"] == "Bearer" and body["expires_in"] == 3600
    assert body["scope"] == "mcp offline_access"
    assert token.headers["cache-control"] == "no-store"
    assert works(mcp, body["access_token"])

    rotated = refresh(mcp, client_id, body["refresh_token"])
    assert rotated.status_code == 200, rotated.text
    assert rotated.json()["refresh_token"] != body["refresh_token"]
    assert works(mcp, rotated.json()["access_token"])


def test_secrets_are_stored_only_hashed(mcp):
    client_id = register(mcp).json()["client_id"]
    code, verifier = get_code(mcp, client_id)
    body = exchange(mcp, client_id, code, verifier).json()
    with sync_conn() as conn:
        dump = json.dumps([
            conn.execute(f"SELECT * FROM {table}").fetchall()
            for table in ("oauth_codes", "oauth_tokens", "oauth_grants")
        ], default=str)
    for secret in (code, body["access_token"], body["refresh_token"]):
        assert secret not in dump


def test_deny_returns_access_denied(mcp):
    client_id = register(mcp).json()["client_id"]
    r = authorize(mcp, client_id, pkce()[1])
    _page, fields = consent_form(mcp, r.headers["location"])
    done = submit(mcp, fields, username="", password="", decision="deny")
    query = query_of(done.headers["location"])
    assert query["error"] == "access_denied" and "code" not in query


# --- negatives: authorize, PKCE, codes ----------------------------------------


@pytest.mark.parametrize("uri", [
    "https://evil.example/cb",
    "https://claude.ai/api/mcp/auth_callback/x",
    "https://claude.ai/api/mcp/auth_callback?next=https://evil.example",
    "http://localhost.evil.example/callback",
    "http://localhost@evil.example/callback",
    "https://localhost/callback",
    "http://localhost:1234/other",
])
def test_registration_refuses_other_redirect_uris(mcp, uri):
    r = register(mcp, uri)
    assert r.status_code == 400 and r.json()["error"] == "invalid_redirect_uri", r.text


def test_authorize_never_redirects_to_an_unregistered_uri(mcp):
    client_id = register(mcp).json()["client_id"]
    for kwargs in (
        {"redirect_uri": "https://evil.example/cb"},
        {"redirect_uri": CALLBACK + "/"},
        {"redirect_uri": "https://evil.example/cb", "response_type": "token"},
    ):
        r = authorize(mcp, client_id, pkce()[1], **kwargs)
        assert r.status_code == 400 and "location" not in r.headers, kwargs
    r = authorize(mcp, "unknown", pkce()[1])
    assert r.status_code == 400 and "location" not in r.headers


@pytest.mark.parametrize("extra,error", [
    ({"code_challenge_method": "plain"}, "invalid_request"),
    ({"code_challenge": None}, "invalid_request"),
    ({"code_challenge": "short"}, "invalid_request"),
    ({"response_type": "token"}, "unsupported_response_type"),
    ({"resource": "https://other.example/mcp"}, "invalid_target"),
    ({"scope": "admin"}, "invalid_scope"),
])
def test_authorize_errors_go_back_with_issuer(mcp, extra, error):
    client_id = register(mcp).json()["client_id"]
    params = dict(extra)
    challenge = params.pop("code_challenge", pkce()[1])
    r = authorize(mcp, client_id, challenge, **params)
    assert r.status_code == 302, r.text
    assert r.headers["location"].startswith(CALLBACK)
    query = query_of(r.headers["location"])
    assert query["error"] == error and query["iss"] == BASE


def test_token_negatives(mcp):
    client_id = register(mcp).json()["client_id"]
    other = register(mcp).json()["client_id"]
    code, verifier = get_code(mcp, client_id)

    def error(r):
        assert r.status_code in (400, 401), r.text
        return r.json()["error"]

    assert error(exchange(mcp, client_id, code, pkce()[0])) == "invalid_grant"
    assert error(exchange(mcp, client_id, code, "short")) == "invalid_request"
    assert error(exchange(mcp, other, code, verifier)) == "invalid_grant"
    assert error(exchange(mcp, client_id, code, verifier,
                          redirect_uri="https://claude.ai/x")) == "invalid_request"
    assert error(exchange(mcp, client_id, code, verifier,
                          resource=f"{BASE}/api")) == "invalid_target"
    with sync_conn() as conn:
        conn.execute("UPDATE oauth_codes SET expires_at = now() - interval '1 second'")
    assert error(exchange(mcp, client_id, code, verifier)) == "invalid_grant"


def test_code_reuse_revokes_what_it_issued(mcp):
    client_id = register(mcp).json()["client_id"]
    code, verifier = get_code(mcp, client_id)
    first = exchange(mcp, client_id, code, verifier).json()
    again = exchange(mcp, client_id, code, verifier)
    assert again.status_code == 400 and again.json()["error"] == "invalid_grant"
    assert not works(mcp, first["access_token"])
    assert refresh(mcp, client_id, first["refresh_token"]).status_code == 400


def test_refresh_reuse_revokes_the_family(mcp):
    client_id, first = connect(mcp)
    second = refresh(mcp, client_id, first["refresh_token"]).json()
    replay = refresh(mcp, client_id, first["refresh_token"])
    assert replay.status_code == 400 and replay.json()["error"] == "invalid_grant"
    assert refresh(mcp, client_id, second["refresh_token"]).status_code == 400
    assert not works(mcp, second["access_token"])


def test_refresh_belongs_to_its_client_and_expires(mcp):
    client_id, body = connect(mcp)
    other = register(mcp).json()["client_id"]
    assert refresh(mcp, other, body["refresh_token"]).status_code == 400
    with sync_conn() as conn:
        conn.execute("UPDATE oauth_tokens SET expires_at = now() - interval '1 second'")
    assert refresh(mcp, client_id, body["refresh_token"]).status_code == 400
    assert not works(mcp, body["access_token"])


def test_grant_lifetime_is_absolute(mcp):
    client_id, body = connect(mcp)
    with sync_conn() as conn:
        conn.execute("UPDATE oauth_grants SET expires_at = now() - interval '1 second'")
    assert not works(mcp, body["access_token"])
    assert refresh(mcp, client_id, body["refresh_token"]).status_code == 400


@pytest.mark.parametrize("which", ["access_token", "refresh_token"])
def test_revocation(mcp, which):
    client_id, body = connect(mcp)
    other = register(mcp).json()["client_id"]
    # another client's request is a silent no-op
    r = mcp.post("/oauth/revoke", data={"token": body[which], "client_id": other})
    assert r.status_code == 200 and works(mcp, body["access_token"])
    r = mcp.post("/oauth/revoke", data={"token": body[which], "client_id": client_id})
    assert r.status_code == 200
    assert not works(mcp, body["access_token"])
    assert refresh(mcp, client_id, body["refresh_token"]).status_code == 400


# --- login and consent --------------------------------------------------------


def _fields(client):
    client_id = register(client).json()["client_id"]
    r = authorize(client, client_id, pkce()[1])
    return consent_form(client, r.headers["location"])[1]


def test_csrf_and_origin(mcp):
    fields = _fields(mcp)
    assert submit(mcp, {**fields, "csrf": "0" * 64}).status_code == 403
    for origin in ("https://evil.example", "null"):
        assert submit(mcp, fields, headers={"Origin": origin}).status_code == 403
    mcp.cookies.clear()
    assert submit(mcp, fields).status_code == 403


def test_tampered_request_is_refused(mcp):
    fields = _fields(mcp)
    r = mcp.get("/oauth/consent", params={"request": fields["request"] + "x"})
    assert r.status_code == 400


@pytest.mark.parametrize("status,text", [
    ("suspended", "Account suspended"), ("pending", "pending approval"),
])
def test_inactive_accounts_cannot_consent(mcp, status, text):
    create_user("zoe", status=status)
    r = submit(mcp, _fields(mcp), username="zoe", password=DEFAULT_USER_PASSWORD)
    assert r.status_code == 403 and text in r.text and "location" not in r.headers


def test_login_is_rate_limited(mcp):
    fields = _fields(mcp)
    codes = [submit(mcp, fields, password="wrong").status_code for _ in range(6)]
    assert codes == [401] * 5 + [429]  # LOGIN_RATE_LIMIT_MAX=5 in conftest
    assert submit(mcp, fields).status_code == 429


def test_suspension_applies_immediately_and_password_change_like_pats(mcp):
    create_user("zoe")
    client_id, body = connect(mcp, username="zoe", password=DEFAULT_USER_PASSWORD)
    set_user_field("zoe", status="suspended")
    assert not works(mcp, body["access_token"])
    assert refresh(mcp, client_id, body["refresh_token"]).status_code == 400
    set_user_field("zoe", status="active")
    assert works(mcp, body["access_token"])
    set_user_field("zoe", password_hash="changed")  # as PATs/JWTs: stays valid
    assert works(mcp, body["access_token"])
    with sync_conn() as conn:
        conn.execute("DELETE FROM users WHERE username = 'zoe'")
    assert not works(mcp, body["access_token"])


# --- token separation ---------------------------------------------------------


def _login(client) -> str:
    return client.post("/api/v1/login", json={
        "username": ADMIN_USER, "password": ADMIN_PASSWORD}).json()["access_token"]


def test_token_separation(mcp):
    client_id, body = connect(mcp)
    for token in (body["access_token"], body["refresh_token"]):
        r = mcp.get("/api/v1/meals", headers={"Authorization": f"Bearer {token}"})
        assert r.status_code == 401
    assert not works(mcp, body["refresh_token"])
    jwt_token = _login(mcp)
    assert not works(mcp, jwt_token)
    pat = mcp.post("/api/v1/me/tokens", json={
        "name": "cc", "current_password": ADMIN_PASSWORD},
        headers={"Authorization": f"Bearer {jwt_token}"}).json()
    assert works(mcp, pat["token"])
    mcp.delete(f"/api/v1/me/tokens/{pat['id']}",
               headers={"Authorization": f"Bearer {jwt_token}"})
    assert not works(mcp, pat["token"])
    assert not works(mcp, "pat_" + "a" * 43)
    r = mcp.post(f"/mcp?access_token={body['access_token']}", json={})
    assert r.status_code == 401


def test_token_for_another_resource_is_refused(mcp):
    _client_id, body = connect(mcp)
    with sync_conn() as conn:
        conn.execute("UPDATE oauth_grants SET resource = 'https://old.example/mcp'")
    assert not works(mcp, body["access_token"])


def test_foreign_browser_origin_is_refused(mcp):
    _client_id, body = connect(mcp)
    r = rpc(mcp, body["access_token"], "tools/list", Origin="https://evil.example")
    assert r.status_code == 403


# --- registration bounds ------------------------------------------------------


def test_registration_is_bounded(monkeypatch):
    with mcp_client(monkeypatch, MCP_MAX_CLIENTS="2", MCP_REGISTER_RATE_MAX="6") as c:
        trusted, _body = connect(c)
        ids = [register(c).json()["client_id"] for _ in range(3)]
        with sync_conn() as conn:
            stored = {r["client_id"] for r in
                      conn.execute("SELECT client_id FROM oauth_clients").fetchall()}
        # the consented client survives; unused ones are evicted oldest first
        assert stored == {trusted, ids[-1]}
        statuses = [register(c).status_code for _ in range(3)]
        assert statuses == [201, 201, 429]
        r = c.post("/oauth/register", content=b"x" * 20000,
                   headers={"Content-Type": "application/json"})
        assert r.status_code == 413


def test_registration_refused_when_every_slot_is_trusted(monkeypatch):
    with mcp_client(monkeypatch, MCP_MAX_CLIENTS="1") as c:
        connect(c)
        assert register(c).status_code == 400


# --- loopback and client metadata documents -----------------------------------


def test_loopback_port_is_ignored(mcp):
    client_id = register(mcp, "http://localhost/callback").json()["client_id"]
    uri = "http://localhost:53211/callback"
    code, verifier = get_code(mcp, client_id, uri)
    assert exchange(mcp, client_id, code, verifier, redirect_uri=uri).status_code == 200


@pytest.fixture
def documents(monkeypatch):
    """Serve metadata documents without the network; records the fetches."""
    served, fetched = {}, []

    async def download(url):
        fetched.append(url)
        return served.get(url)

    async def public(host):
        return True

    monkeypatch.setattr(cimd, "_download", download)
    monkeypatch.setattr(cimd, "_resolves_publicly", public)
    served[CC_DOC] = json.dumps({
        "client_id": CC_DOC, "client_name": "Claude Code",
        "redirect_uris": ["http://localhost/callback", "http://127.0.0.1/callback",
                          "https://evil.example/cb"],
        "token_endpoint_auth_method": "none",
    }).encode()
    return served, fetched


def test_client_metadata_document_flow(documents, monkeypatch):
    _served, fetched = documents
    with mcp_client(monkeypatch) as c:
        uri = "http://127.0.0.1:40111/callback"
        verifier, challenge = pkce()
        r = authorize(c, CC_DOC, challenge, uri)
        assert r.status_code == 302, r.text
        page, fields = consent_form(c, r.headers["location"])
        assert "Claude Code" in page.text and "127.0.0.1:40111" in page.text
        assert "this device" in page.text
        code = query_of(submit(c, fields).headers["location"])["code"]
        body = exchange(c, CC_DOC, code, verifier, redirect_uri=uri).json()
        assert works(c, body["access_token"])
        assert refresh(c, CC_DOC, body["refresh_token"]).status_code == 200
        assert fetched == [CC_DOC]  # cached
        # listed in the document but not allowed by this server
        r = authorize(c, CC_DOC, challenge, "https://evil.example/cb")
        assert r.status_code == 400 and "location" not in r.headers


@pytest.mark.parametrize("url", [
    "https://evil.example/client.json", "http://claude.ai/client.json",
    "https://claude.ai:8443/client.json", "https://claude.ai@evil.example/c.json",
    "https://evil.example@claude.ai/c.json", "https://claude.ai/",
    "https://claude.ai.evil.example/c.json", "https://169.254.169.254/latest",
])
def test_client_metadata_is_never_fetched_from_elsewhere(documents, url):
    _served, fetched = documents
    assert asyncio.run(cimd.fetch(url, ["claude.ai"])) is None
    assert fetched == []


def test_client_metadata_validation_and_private_addresses(documents, monkeypatch):
    served, fetched = documents
    url = "https://claude.ai/x"
    served[url] = json.dumps({"client_id": "https://claude.ai/other",
                              "client_name": "x", "redirect_uris": []}).encode()
    assert asyncio.run(cimd.fetch(url, ["claude.ai"])) is None
    cimd.clear_cache()
    monkeypatch.undo()
    fetched.clear()
    assert asyncio.run(cimd._resolves_publicly("127.0.0.1")) is False
    assert asyncio.run(cimd._resolves_publicly("10.0.0.5")) is False
    assert asyncio.run(cimd._resolves_publicly("8.8.8.8")) is True


@pytest.mark.parametrize("suspend", [False, True])
def test_losing_the_redeem_race_is_invalid_grant(mcp, monkeypatch, suspend):
    """The state changes between the SDK's load and the exchange."""
    create_user("zoe")
    client_id, body = connect(mcp, username="zoe", password=DEFAULT_USER_PASSWORD)
    original = Provider.load_refresh_token

    async def then_change(self, client, token):
        loaded = await original(self, client, token)
        if suspend:
            set_user_field("zoe", status="suspended")
        else:
            with sync_conn() as conn:
                conn.execute("UPDATE oauth_tokens SET used_at = now()"
                             " WHERE kind = 'refresh'")
        return loaded

    monkeypatch.setattr(Provider, "load_refresh_token", then_change)
    r = refresh(mcp, client_id, body["refresh_token"])
    assert r.status_code == 400 and r.json()["error"] == "invalid_grant", r.text
    set_user_field("zoe", status="active")
    # a lost race is a replay (revoked); a suspension is not
    assert works(mcp, body["access_token"]) is suspend


# --- pre-authentication throttle ----------------------------------------------


def test_failed_auth_is_throttled_before_the_database(monkeypatch):
    with mcp_client(monkeypatch, MCP_AUTH_FAIL_RATE_MAX="3") as c:
        client_id, body = connect(c)
        idle = connect(c)[1]  # never used on /mcp before the flood
        jwt_token = _login(c)
        pats = [c.post("/api/v1/me/tokens", json={
            "name": n, "current_password": ADMIN_PASSWORD},
            headers={"Authorization": f"Bearer {jwt_token}"}).json()["token"]
            for n in ("used", "unused")]
        assert works(c, pats[0])

        lookups = []
        original = tokens.authenticate_pat

        async def counting(conn, token, **kwargs):
            lookups.append(token)
            return await original(conn, token, **kwargs)

        monkeypatch.setattr(tokens, "authenticate_pat", counting)

        def status(token):
            return rpc(c, token, "tools/list").status_code

        assert [status(f"pat_junk{i}") for i in range(6)] == [401] * 3 + [429] * 3
        assert len(lookups) == 3
        assert status("mcp_at_forged.0123") == 429
        # genuine credentials behind the same address are not affected
        assert status(body["access_token"]) == 200
        assert status(idle["access_token"]) == 200
        assert status(pats[0]) == 200
        assert status(pats[1]) == 429  # documented: not yet seen by this process
        # anonymous discovery has its own budget
        assert c.post("/mcp", json={}).status_code == 401
        # a genuine but dead token cannot hammer the database either
        c.post("/oauth/revoke", data={
            "token": body["access_token"], "client_id": client_id})
        assert [status(body["access_token"]) for _ in range(5)] == [401] * 3 + [429] * 2


def test_successes_do_not_spend_the_failure_budget(monkeypatch):
    with mcp_client(monkeypatch, MCP_AUTH_FAIL_RATE_MAX="1") as c:
        jwt_token = _login(c)
        pat = c.post("/api/v1/me/tokens", json={
            "name": "x", "current_password": ADMIN_PASSWORD},
            headers={"Authorization": f"Bearer {jwt_token}"}).json()["token"]
        assert works(c, pat)  # first use goes through the per-IP bucket
        assert rpc(c, "pat_junk", "tools/list").status_code == 401
        assert rpc(c, "pat_junk", "tools/list").status_code == 429


# --- revocation, housekeeping, resource ---------------------------------------


@pytest.mark.parametrize("which", ["access_token", "refresh_token"])
def test_revocation_works_while_suspended(mcp, which):
    create_user("zoe")
    client_id, body = connect(mcp, username="zoe", password=DEFAULT_USER_PASSWORD)
    set_user_field("zoe", status="suspended")
    r = mcp.post("/oauth/revoke", data={"token": body[which], "client_id": client_id})
    assert r.status_code == 200
    set_user_field("zoe", status="active")
    assert not works(mcp, body["access_token"])
    assert refresh(mcp, client_id, body["refresh_token"]).status_code == 400


def test_housekeeping_spares_a_code_being_exchanged(mcp):
    client_id = register(mcp).json()["client_id"]
    code, _verifier = get_code(mcp, client_id)

    def grants_left_after(expired: str) -> int:
        with sync_conn() as conn:
            conn.execute("UPDATE oauth_codes SET expires_at = now() - %s::interval"
                         " WHERE code_hash = %s",
                         (expired, hashlib.sha256(code.encode()).hexdigest()))
        get_code(mcp, client_id)  # another consent runs the housekeeping
        with sync_conn() as conn:
            return conn.execute(
                "SELECT count(*) AS n FROM oauth_codes WHERE code_hash = %s",
                (hashlib.sha256(code.encode()).hexdigest(),)).fetchone()["n"]

    assert grants_left_after("1 second") == 1
    assert grants_left_after("1 hour") == 0


def test_refresh_for_a_former_resource_is_invalid_grant(mcp):
    client_id, body = connect(mcp)
    with sync_conn() as conn:
        conn.execute("UPDATE oauth_grants SET resource = 'https://old.example/mcp'")
    r = refresh(mcp, client_id, body["refresh_token"])
    assert r.status_code == 400 and r.json()["error"] == "invalid_grant", r.text


# --- truly parallel redemption ------------------------------------------------


def _both_loaded_first(monkeypatch, name):
    """Hold each request after its load until the other has loaded too."""
    original = getattr(Provider, name)
    barrier = asyncio.Barrier(2)

    async def load(self, client, value):
        loaded = await original(self, client, value)
        async with asyncio.timeout(20):
            await barrier.wait()
        return loaded

    monkeypatch.setattr(Provider, name, load)


@pytest.mark.parametrize("grant", ["code", "refresh"])
def test_parallel_redemption_has_one_winner_and_revokes(mcp, monkeypatch, grant):
    if grant == "code":
        client_id = register(mcp).json()["client_id"]
        code, verifier = get_code(mcp, client_id)
        _both_loaded_first(monkeypatch, "load_authorization_code")

        def redeem():
            return exchange(mcp, client_id, code, verifier)
    else:
        client_id, body = connect(mcp)
        _both_loaded_first(monkeypatch, "load_refresh_token")

        def redeem():
            return refresh(mcp, client_id, body["refresh_token"])

    first, second = sorted(parallel(redeem, redeem), key=lambda r: r.status_code)
    assert (first.status_code, second.status_code) == (200, 400), second.text
    assert second.json()["error"] == "invalid_grant"
    assert not works(mcp, first.json()["access_token"])
    with sync_conn() as conn:
        grants = conn.execute("SELECT revoked_at FROM oauth_grants").fetchall()
    assert [g["revoked_at"] is not None for g in grants] == [True]


# --- metadata fetch guards ----------------------------------------------------


@pytest.mark.parametrize("url", [
    "https://claude.ai/c.json?v=1", "https://claude.ai/c.json?",
    "https://claude.ai/a\x01b", "https://claude.ai/a\nb", "https://claude.ai/a b",
    "https://claude.ai/a\x7f", "https://claude.ai/é",
])
def test_client_metadata_url_is_strict(documents, url):
    _served, fetched = documents
    assert asyncio.run(cimd.fetch(url, ["claude.ai"])) is None
    assert fetched == []


def test_unprintable_client_id_is_a_400_not_a_500(mcp):
    r = authorize(mcp, "https://claude.ai/a\x01b", pkce()[1])
    assert r.status_code == 400, r.text


def test_failed_refetch_serves_the_last_good_document(documents, monkeypatch):
    served, fetched = documents
    clock = [1000.0]
    monkeypatch.setattr(cimd.time, "monotonic", lambda: clock[0])

    def fetch(url=CC_DOC):
        return asyncio.run(cimd.fetch(url, ["claude.ai"]))

    good = fetch()
    assert good["client_name"] == "Claude Code"
    served.clear()
    clock[0] += cimd.CACHE_SECONDS + 1
    assert fetch() == good and len(fetched) == 2
    assert fetch() == good and len(fetched) == 2  # failure cached
    # any number of failing URLs cannot push the good document out
    for i in range(cimd.CACHE_MAX + 5):
        assert fetch(f"https://claude.ai/nope{i}") is None
    assert len(cimd._failed) == cimd.CACHE_MAX
    assert fetch() == good


@pytest.mark.parametrize("status,headers,size,ok", [
    (200, {}, cimd.MAX_BYTES, True),
    (200, {}, cimd.MAX_BYTES + 1, False),
    (302, {"Location": "https://evil.example/x"}, 2, False),
    (404, {}, 2, False),
    (500, {}, 2, False),
])
def test_download_guards(monkeypatch, status, headers, size, ok):
    seen = []

    def handler(request):
        seen.append(str(request.url))
        return httpx.Response(status, headers=headers, content=b"x" * size)

    real = httpx.AsyncClient
    monkeypatch.setattr(cimd.httpx, "AsyncClient", lambda **kwargs: real(
        transport=httpx.MockTransport(handler), **kwargs))
    body = asyncio.run(cimd._download("https://claude.ai/c.json"))
    assert body == (b"x" * size if ok else None)
    assert seen == ["https://claude.ai/c.json"]  # redirects are not followed


# --- self-service account deletion --------------------------------------------


def test_deleting_the_account_ends_every_mcp_connection(mcp):
    """Two connected clients, a rotated refresh token, a code nobody redeemed yet
    and a logged meal: after POST /me/delete nothing of it works or is left."""
    uid = create_user("leaver", DEFAULT_USER_PASSWORD)
    keeper = create_user("keeper", DEFAULT_USER_PASSWORD)
    login = {"username": "leaver", "password": DEFAULT_USER_PASSWORD}
    first_id, first = connect(mcp, **login)
    _second_id, second = connect(mcp, **login)
    rotated = refresh(mcp, first_id, first["refresh_token"]).json()
    open_id = register(mcp).json()["client_id"]
    open_code, verifier = get_code(mcp, open_id, **login)
    _kid, kept = connect(mcp, username="keeper", password=DEFAULT_USER_PASSWORD)
    failed, _ = call(mcp, second["access_token"], "log_meal", {
        "date": "2026-12-28", "request_id": "r-1",
        "items": [{"label": "Soup", "calories": 200}],
    })
    assert not failed
    assert all(works(mcp, t["access_token"]) for t in (rotated, second, kept))

    jwt = mcp.post("/api/v1/login", json=login).json()["access_token"]
    r = mcp.post("/api/v1/me/delete", headers={"Authorization": f"Bearer {jwt}"},
                 json={"current_password": DEFAULT_USER_PASSWORD})
    assert r.status_code == 204, r.text

    for tokens_ in (first, rotated, second):
        assert not works(mcp, tokens_["access_token"])
    assert refresh(mcp, first_id, rotated["refresh_token"]).status_code == 400
    assert exchange(mcp, open_id, open_code, verifier).status_code == 400
    with sync_conn() as conn:
        grants = conn.execute("SELECT user_id FROM oauth_grants").fetchall()
        assert [g["user_id"] for g in grants] == [keeper]
        for table in ("oauth_codes", "oauth_tokens"):
            assert conn.execute(
                f"SELECT count(*) AS n FROM {table} t WHERE NOT EXISTS"
                " (SELECT 1 FROM oauth_grants g WHERE g.id = t.grant_id"
                "  AND g.user_id = %s)", (keeper,)
            ).fetchone()["n"] == 0
        assert conn.execute("SELECT count(*) AS n FROM mcp_meal_requests"
                            " WHERE user_id = %s", (uid,)).fetchone()["n"] == 0
    assert works(mcp, kept["access_token"])
