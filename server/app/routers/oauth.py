"""HTTP surface of the remote MCP server and its OAuth 2.1 server (docs/MCP.md).

Mounted by main.create_app() only when MCP_ENABLED. Thin like every router:
protocol handling is the MCP SDK's, storage and policy live in app/oauth.py,
tools in app/mcp_tools.py. What is here: discovery documents, the login +
consent page, rate limits, and the /mcp transport behind the bearer check.

These routes answer in the OAuth / MCP wire shapes, not the REST envelope.
"""

import base64
import hashlib
import hmac
import html
import re
import secrets
from contextlib import asynccontextmanager
from urllib.parse import urlsplit

from mcp.server.auth.handlers.authorize import AuthorizationHandler
from mcp.server.auth.handlers.register import RegistrationHandler
from mcp.server.auth.handlers.revoke import RevocationHandler
from mcp.server.auth.handlers.token import TokenHandler
from mcp.server.auth.middleware.auth_context import AuthContextMiddleware
from mcp.server.auth.middleware.bearer_auth import BearerAuthBackend, RequireAuthMiddleware
from mcp.server.auth.middleware.client_auth import ClientAuthenticator
from mcp.server.auth.provider import construct_redirect_uri
from mcp.server.auth.settings import ClientRegistrationOptions
from mcp.server.transport_security import (
    RequestBodyLimitMiddleware,
    TransportSecuritySettings,
)
from mcp.shared.auth import InvalidRedirectUriError
from pydantic import AnyHttpUrl
from starlette.datastructures import Headers
from starlette.middleware.authentication import AuthenticationMiddleware
from starlette.requests import Request
from starlette.responses import HTMLResponse, JSONResponse, RedirectResponse, Response
from starlette.routing import Route, request_response

from .. import users
from ..deps import (
    LOGIN_LIMITER,
    OAUTH_LIMITER,
    _client_ip,
    _too_many_requests,
    clear_login_failures,
    login_throttle_blocked,
    record_login_failure,
)
from ..db import get_pool
from ..mcp_tools import build_server
from ..oauth import (
    SCOPE,
    SCOPES,
    McpTokenVerifier,
    Provider,
    RevocationLookup,
    is_loopback,
)

FORM_MAX_BYTES = 16 * 1024
MCP_MAX_BYTES = 256 * 1024
_VERIFIER_RE = re.compile(r"\A[A-Za-z0-9._~-]{43,128}\Z")
NO_STORE = {"Cache-Control": "no-store"}

_STYLE = (
    "body{font-family:system-ui,sans-serif;max-width:24rem;margin:2rem auto;"
    "padding:0 1rem;line-height:1.4}label{display:block;margin:.75rem 0}"
    "input{display:block;width:100%;box-sizing:border-box;padding:.5rem}"
    "button{padding:.5rem 1.25rem;margin-right:.5rem}"
    ".warn{border-left:4px solid #c60;padding-left:.75rem}.err{color:#b00}"
)
_STYLE_HASH = base64.b64encode(hashlib.sha256(_STYLE.encode()).digest()).decode()


def _page(body: str, status: int = 200, form_target: str = "") -> HTMLResponse:
    # form-action also governs the redirect that answers the form, so the
    # client's callback origin has to be listed.
    csp = (
        f"default-src 'none'; style-src 'sha256-{_STYLE_HASH}';"
        f" form-action 'self' {form_target}; frame-ancestors 'none'; base-uri 'none'"
    )
    return HTMLResponse(
        "<!doctype html><html lang=en><meta charset=utf-8>"
        "<meta name=viewport content='width=device-width,initial-scale=1'>"
        f"<title>Diet Tracker</title><style>{_STYLE}</style>{body}",
        status_code=status,
        headers={
            **NO_STORE,
            "Content-Security-Policy": csp,
            # not the app default no-referrer: that would blank the Origin
            # header of the form post, which is checked
            "Referrer-Policy": "same-origin",
        },
    )


def _csp_source(uri: str) -> str:
    parts = urlsplit(uri)
    # CSP source lists cannot express an IPv6 literal.
    return f"{parts.scheme}:" if ":" in (parts.hostname or "") else (
        f"{parts.scheme}://{parts.netloc}"
    )


class McpHttp:
    def __init__(self, settings):
        self.settings = settings
        self.provider = Provider(settings)
        self._manager = None
        base = settings.mcp_public_url
        self.secure = base.startswith("https://")
        self.csrf_cookie = "__Host-mcp_csrf" if self.secure else "mcp_csrf"
        self._csrf_key = hmac.new(
            settings.jwt_secret.encode(), b"mcp-csrf", hashlib.sha256
        ).digest()
        authenticator = ClientAuthenticator(self.provider)
        self._authorize = AuthorizationHandler(self.provider)
        self._token = TokenHandler(self.provider, authenticator)
        self._revoke = RevocationHandler(RevocationLookup(self.provider), authenticator)
        self._register = RegistrationHandler(
            self.provider,
            options=ClientRegistrationOptions(
                enabled=True, valid_scopes=SCOPES, default_scopes=SCOPES
            ),
        )
        self.verifier = McpTokenVerifier(self.provider)
        self._authenticated = AuthenticationMiddleware(
            AuthContextMiddleware(RequireAuthMiddleware(
                self._serve_mcp,
                [SCOPE],
                AnyHttpUrl(f"{base}/.well-known/oauth-protected-resource/mcp"),
                scopes_supported=[SCOPE],
            )),
            backend=BearerAuthBackend(
                self.verifier,
                resource_server_url=AnyHttpUrl(settings.mcp_resource_url),
            ),
        )

    # -- transport

    async def mcp_app(self, scope, receive, send):
        """Throttle failed authentication BEFORE the token reaches the database.

        Only 401s count. A token known to be genuine has its own budget, so
        strangers sharing the address (a tunnel) cannot lock its holder out.
        """
        if scope["type"] != "http":
            await self._authenticated(scope, receive, send)
            return
        header = Headers(scope=scope).get("authorization", "")
        token = header[7:] if header[:7].lower() == "bearer " else ""
        limit = self.settings.mcp_auth_fail_rate_max
        if not token:
            # No database work and every client's first step, so more generous.
            key, limit = f"mcp-anon:{_client_ip(scope)}", self.settings.rate_limit_max
        elif self.verifier.is_genuine(token):
            key = "mcp-token:" + hashlib.sha256(token.encode()).hexdigest()
        else:
            key = f"mcp-fail:{_client_ip(scope)}"
        # Reserve before, refund on success: parallel floods cannot slip past.
        if not OAUTH_LIMITER.allow(key, limit, self.settings.rate_limit_window_seconds):
            await _too_many_requests()(scope, receive, send)
            return

        async def watch(message):
            if message["type"] == "http.response.start" and message["status"] != 401:
                OAUTH_LIMITER.refund(key)
            await send(message)

        await self._authenticated(scope, receive, watch)

    @asynccontextmanager
    async def run(self):
        """App-lifespan hook: a session manager can only be run once."""
        server = build_server(self.settings.version)
        server.streamable_http_app(
            stateless_http=True,
            json_response=True,
            max_request_body_size=MCP_MAX_BYTES,
            # Host is not checked (a proxy owns it and every request needs a
            # bearer); a browser Origin other than these is refused.
            transport_security=TransportSecuritySettings(
                enable_dns_rebinding_protection=True,
                validate_host=False,
                allowed_origins=[self.settings.mcp_public_url, "https://claude.ai"],
            ),
        )
        async with server.session_manager.run():
            self._manager = server.session_manager
            try:
                yield
            finally:
                self._manager = None

    async def _serve_mcp(self, scope, receive, send):
        key = f"mcp:{scope['user'].access_token.subject}"
        if not OAUTH_LIMITER.allow(
            key, self.settings.rate_limit_max, self.settings.rate_limit_window_seconds
        ):
            await _too_many_requests()(scope, receive, send)
            return
        await self._manager.handle_request(scope, receive, send)

    # -- discovery

    async def resource_metadata(self, request: Request) -> Response:
        return JSONResponse({
            "resource": self.settings.mcp_resource_url,
            "authorization_servers": [self.settings.mcp_public_url],
            "scopes_supported": [SCOPE],
            "bearer_methods_supported": ["header"],
            "resource_name": "Diet Tracker",
        }, headers=NO_STORE)

    async def server_metadata(self, request: Request) -> Response:
        base = self.settings.mcp_public_url
        return JSONResponse({
            "issuer": base,
            "authorization_endpoint": f"{base}/oauth/authorize",
            "token_endpoint": f"{base}/oauth/token",
            "registration_endpoint": f"{base}/oauth/register",
            "revocation_endpoint": f"{base}/oauth/revoke",
            "response_types_supported": ["code"],
            "grant_types_supported": ["authorization_code", "refresh_token"],
            "code_challenge_methods_supported": ["S256"],
            "token_endpoint_auth_methods_supported": ["none"],
            "revocation_endpoint_auth_methods_supported": ["none"],
            "scopes_supported": SCOPES,
            "client_id_metadata_document_supported": bool(
                self.settings.mcp_cimd_host_list
            ),
            "authorization_response_iss_parameter_supported": True,
        }, headers=NO_STORE)

    async def not_found(self, request: Request) -> Response:
        return JSONResponse({"error": "not_found"}, status_code=404)

    # -- OAuth endpoints

    def _limited(self, request: Request, bucket: str, limit: int) -> bool:
        return not OAUTH_LIMITER.allow(
            f"{bucket}:{_client_ip(request.scope)}", limit,
            self.settings.rate_limit_window_seconds,
        )

    async def authorize(self, request: Request) -> Response:
        if self._limited(request, "authorize", self.settings.rate_limit_max):
            return _too_many_requests()
        response = await self._authorize.handle(request)
        # RFC 9207: error redirects back to the client carry our issuer too.
        location = response.headers.get("location")
        consent = f"{self.settings.mcp_public_url}/oauth/consent?"
        if location and not location.startswith(consent):
            response.headers["location"] = construct_redirect_uri(
                location, iss=self.settings.mcp_public_url
            )
        return response

    async def token(self, request: Request) -> Response:
        if self._limited(request, "token", self.settings.rate_limit_max):
            return _too_many_requests()
        form = await request.form()
        error = None
        verifier = form.get("code_verifier")
        resource = form.get("resource")
        if form.get("grant_type") == "authorization_code" and not (
            isinstance(verifier, str) and _VERIFIER_RE.match(verifier)
        ):
            error = "invalid_request"
        elif resource and not (
            isinstance(resource, str) and self.provider.accepts_resource(resource)
        ):
            error = "invalid_target"
        if error:
            return JSONResponse({"error": error}, status_code=400, headers=NO_STORE)
        return await self._token.handle(request)

    async def revoke(self, request: Request) -> Response:
        if self._limited(request, "revoke", self.settings.rate_limit_max):
            return _too_many_requests()
        return await self._revoke.handle(request)

    async def register(self, request: Request) -> Response:
        if self._limited(request, "register", self.settings.mcp_register_rate_max):
            return _too_many_requests()
        return await self._register.handle(request)

    # -- login + consent

    def _csrf_token(self, cookie: str, blob: str) -> str:
        return hmac.new(
            self._csrf_key, f"{cookie}.{blob}".encode(), hashlib.sha256
        ).hexdigest()

    async def _pending(self, blob: str):
        """(request, client) for a consent blob that is still valid."""
        pending = self.provider.read_consent(blob)
        if pending is None:
            return None, None
        client = await self.provider.get_client(pending["cid"])
        if client is None:
            return None, None
        try:
            client.validate_redirect_uri(pending["uri"])
        except InvalidRedirectUriError:
            return None, None
        return pending, client

    def _expired(self) -> Response:
        return _page(
            "<h1>Sign-in request expired</h1><p>Go back to the application and"
            " connect again.</p>",
            400,
        )

    def _form(self, blob: str, pending: dict, client, cookie: str,
              error: str = "", status: int = 200) -> Response:
        uri = pending["uri"]
        name = html.escape(client.client_name)
        host = html.escape(urlsplit(uri).netloc)
        notes = [
            f"Identity published by <b>{html.escape(client.verified_host)}</b>."
            if client.verified_host else
            "The application chose this name itself; it is not verified."
        ]
        if is_loopback(uri):
            notes.append(
                "It will receive access through a program on <b>this device</b>."
                " Continue only if you just started the connection yourself."
            )
        body = (
            f"<h1>Allow {name} to access your food diary?</h1>"
            f"<p>You will be sent to <b>{host}</b>.</p>"
            f"<p class=warn>{' '.join(notes)}</p>"
            "<p>It will be able to search foods, read your logged meals and add"
            " new ones.</p>"
            + (f"<p class=err role=alert>{html.escape(error)}</p>" if error else "")
            + "<form method=post action='/oauth/consent'>"
            f"<input type=hidden name=request value='{html.escape(blob)}'>"
            f"<input type=hidden name=csrf value='{self._csrf_token(cookie, blob)}'>"
            "<label>Username<input name=username autocomplete=username required></label>"
            "<label>Password<input name=password type=password"
            " autocomplete=current-password required></label>"
            "<button name=decision value=allow>Allow</button>"
            "<button name=decision value=deny formnovalidate>Deny</button></form>"
        )
        response = _page(body, status, _csp_source(uri))
        response.set_cookie(
            self.csrf_cookie, cookie, path="/", secure=self.secure,
            httponly=True, samesite="lax", max_age=600,
        )
        return response

    async def consent(self, request: Request) -> Response:
        if request.method == "POST":
            return await self._consent_post(request)
        if self._limited(request, "consent", self.settings.rate_limit_max):
            return _too_many_requests()
        blob = request.query_params.get("request", "")
        pending, client = await self._pending(blob)
        if pending is None:
            return self._expired()
        # Reused so that a second tab does not invalidate the first.
        cookie = request.cookies.get(self.csrf_cookie) or secrets.token_urlsafe(24)
        return self._form(blob, pending, client, cookie)

    async def _consent_post(self, request: Request) -> Response:
        settings = self.settings
        # Same per-IP budget as POST /api/v1/login: it is the same password.
        if not LOGIN_LIMITER.allow(
            _client_ip(request.scope), settings.login_rate_limit_max,
            settings.rate_limit_window_seconds,
        ):
            return _too_many_requests()
        form = await request.form()
        field = {k: v if isinstance(v, str) else "" for k, v in form.items()}
        blob = field.get("request", "")
        cookie = request.cookies.get(self.csrf_cookie, "")
        origin = request.headers.get("origin")
        if (
            (origin is not None and origin != settings.mcp_public_url)
            or not cookie
            or not hmac.compare_digest(
                field.get("csrf", "").encode(), self._csrf_token(cookie, blob).encode()
            )
        ):
            return _page(
                "<h1>Request rejected</h1><p>Reload the sign-in page from the"
                " application and try again.</p>",
                403,
            )
        pending, client = await self._pending(blob)
        if pending is None:
            return self._expired()

        def back(**params) -> Response:
            return RedirectResponse(
                construct_redirect_uri(
                    pending["uri"], **params, state=pending["st"],
                    iss=settings.mcp_public_url,
                ),
                status_code=303,
                headers=NO_STORE,
            )

        if field.get("decision") != "allow":
            return back(error="access_denied")

        username, password = field.get("username", ""), field.get("password", "")

        def retry(message: str, status: int) -> Response:
            return self._form(blob, pending, client, cookie, message, status)

        if "\x00" in username or "\x00" in password:
            return retry("Invalid username or password.", 401)
        if login_throttle_blocked(username):
            return retry("Too many attempts. Try again later.", 429)
        async with get_pool().connection() as conn:
            try:
                row = await users.authenticate(conn, username, password)
            except users.InvalidCredentials:
                record_login_failure(username)
                return retry("Invalid username or password.", 401)
            except users.AccountNotActive as exc:
                return retry(
                    {"suspended": "Account suspended.",
                     "unconfirmed": "Confirm your email address in the app first."}
                    .get(exc.status, "Account pending approval."),
                    403,
                )
            clear_login_failures(username)
            code = await self.provider.issue_code(conn, row["id"], pending)
        return back(code=code)


def install(app, settings) -> McpHttp:
    """Add the MCP/OAuth routes; the returned object's run() goes in lifespan."""
    mcp = McpHttp(settings)

    def add(path: str, handler, methods: list[str], limit: int = FORM_MAX_BYTES):
        app.router.routes.append(Route(
            path,
            RequestBodyLimitMiddleware(request_response(handler), limit),
            methods=methods,
        ))

    for path in ("/.well-known/oauth-protected-resource/mcp",
                 "/.well-known/oauth-protected-resource"):
        add(path, mcp.resource_metadata, ["GET"])
    add("/.well-known/oauth-authorization-server", mcp.server_metadata, ["GET"])
    # Any other discovery probe must be a 404, not the web app's index.html.
    add("/.well-known/{rest:path}", mcp.not_found, ["GET"])
    add("/oauth/authorize", mcp.authorize, ["GET", "POST"])
    add("/oauth/consent", mcp.consent, ["GET", "POST"])
    add("/oauth/token", mcp.token, ["POST"])
    add("/oauth/revoke", mcp.revoke, ["POST"])
    add("/oauth/register", mcp.register, ["POST"])
    for path in ("/mcp", "/mcp/"):
        app.router.routes.append(Route(path, _Asgi(mcp.mcp_app)))
    return mcp


class _Asgi:
    """Starlette treats a plain function or method endpoint as request->response;
    an object with __call__ is mounted as ASGI, for every method."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        await self.app(scope, receive, send)
