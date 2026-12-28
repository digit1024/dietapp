"""Shared helpers for test_oauth.py and test_mcp_tools.py."""

import base64
import hashlib
import re
import secrets
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from urllib.parse import parse_qs, urlsplit

from conftest import ADMIN_PASSWORD, ADMIN_USER, reset_db, sync_conn
from fastapi.testclient import TestClient

from app import cimd
from app.config import get_settings
from app.deps import reset_rate_limits
from app.main import create_app

BASE = "https://diet.test"
RESOURCE = f"{BASE}/mcp"
CALLBACK = "https://claude.ai/api/mcp/auth_callback"


@contextmanager
def mcp_client(monkeypatch, **env):
    """A fresh app with MCP enabled (the module-level `app` stays disabled)."""
    for key, value in {"MCP_ENABLED": "true", "MCP_PUBLIC_URL": BASE, **env}.items():
        monkeypatch.setenv(key, value)
    get_settings.cache_clear()
    reset_rate_limits()
    reset_db()
    with sync_conn() as conn:
        conn.execute("TRUNCATE oauth_clients")
    cimd.clear_cache()
    try:
        with TestClient(create_app(), base_url=BASE) as client:
            yield client
    finally:
        monkeypatch.undo()
        get_settings.cache_clear()
        reset_rate_limits()


def pkce() -> tuple[str, str]:
    verifier = secrets.token_urlsafe(48)
    digest = hashlib.sha256(verifier.encode()).digest()
    return verifier, base64.urlsafe_b64encode(digest).rstrip(b"=").decode()


def register(client, redirect_uri=CALLBACK, **extra):
    return client.post("/oauth/register", json={
        "client_name": "Claude", "redirect_uris": [redirect_uri],
        "token_endpoint_auth_method": "none", **extra,
    })


def authorize(client, client_id, challenge, redirect_uri=CALLBACK, **extra):
    params = {
        "response_type": "code", "client_id": client_id,
        "redirect_uri": redirect_uri, "code_challenge": challenge,
        "code_challenge_method": "S256", "state": "st-1",
        "resource": RESOURCE, "scope": "mcp offline_access", **extra,
    }
    params = {k: v for k, v in params.items() if v is not None}
    return client.get("/oauth/authorize", params=params, follow_redirects=False)


def consent_form(client, consent_url):
    page = client.get(consent_url)
    assert page.status_code == 200, page.text
    fields = dict(re.findall(r"name=(request|csrf) value='([^']*)'", page.text))
    return page, fields


def submit(client, fields, username=ADMIN_USER, password=ADMIN_PASSWORD,
           decision="allow", headers=None):
    return client.post("/oauth/consent", data={
        **fields, "username": username, "password": password, "decision": decision,
    }, headers=headers or {"Origin": BASE}, follow_redirects=False)


def query_of(url: str) -> dict:
    return {k: v[0] for k, v in parse_qs(urlsplit(url).query).items()}


def get_code(client, client_id, redirect_uri=CALLBACK, **login):
    verifier, challenge = pkce()
    r = authorize(client, client_id, challenge, redirect_uri)
    assert r.status_code == 302, r.text
    _page, fields = consent_form(client, r.headers["location"])
    done = submit(client, fields, **login)
    assert done.status_code == 303, done.text
    return query_of(done.headers["location"])["code"], verifier


def exchange(client, client_id, code, verifier, redirect_uri=CALLBACK, **extra):
    return client.post("/oauth/token", data={
        "grant_type": "authorization_code", "client_id": client_id, "code": code,
        "code_verifier": verifier, "redirect_uri": redirect_uri,
        "resource": RESOURCE, **extra,
    })


def refresh(client, client_id, token):
    return client.post("/oauth/token", data={
        "grant_type": "refresh_token", "client_id": client_id,
        "refresh_token": token, "resource": RESOURCE,
    })


def connect(client, **login) -> tuple[str, dict]:
    """(client_id, token response) after the whole flow."""
    client_id = register(client).json()["client_id"]
    code, verifier = get_code(client, client_id, **login)
    r = exchange(client, client_id, code, verifier)
    assert r.status_code == 200, r.text
    return client_id, r.json()


def parallel(*calls) -> list:
    """Run thunks at the same time against the app's one event loop."""
    with ThreadPoolExecutor(len(calls)) as pool:
        return [f.result(timeout=60) for f in [pool.submit(c) for c in calls]]


def rpc(client, token, method, params=None, **headers):
    return client.post("/mcp", json={
        "jsonrpc": "2.0", "id": 1, "method": method, "params": params or {},
    }, headers={
        "Authorization": f"Bearer {token}",
        "Accept": "application/json, text/event-stream", **headers,
    })


def call(client, token, tool, arguments) -> tuple[bool, object]:
    """(is_error, structured result or error text) of one tool call."""
    r = rpc(client, token, "tools/call", {"name": tool, "arguments": arguments})
    assert r.status_code == 200, r.text
    result = r.json()["result"]
    if result.get("isError"):
        return True, result["content"][0]["text"]
    return False, result["structuredContent"]
