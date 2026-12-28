"""OAuth 2.1 authorization-server domain for the MCP endpoint (docs/MCP.md).

The protocol handlers (authorize, token, register, revoke, client auth, PKCE
verification) are the official MCP SDK's; this module is the storage and
policy behind them, implemented as the SDK's provider interface. No FastAPI.

Invariants:

* Codes and tokens are random 256-bit values stored only as SHA-256.
* A code is single use; redeeming it twice revokes the grant.
* Refresh tokens rotate; presenting a rotated one revokes the grant.
* Every client is public (PKCE); no client secret is ever stored.
* Tokens are bound to the MCP resource URL and mean nothing to the REST API.
* The account is re-read on every use, so suspension and deletion apply
  immediately. A password change does not revoke, matching JWTs and PATs.
"""

import hashlib
import hmac
import json
import re
import secrets
import time
from urllib.parse import urlsplit

import jwt
from mcp.server.auth.provider import (
    AccessToken,
    AuthorizationCode,
    AuthorizationParams,
    AuthorizeError,
    RefreshToken,
    RegistrationError,
    TokenError,
)
from mcp.shared.auth import InvalidRedirectUriError, OAuthClientInformationFull, OAuthToken
from pydantic import AnyUrl

from . import cimd, security, tokens, users
from .db import get_pool

SCOPE = "mcp"
SCOPES = [SCOPE, "offline_access"]
GRANT_TYPES = ["authorization_code", "refresh_token"]

ACCESS_PREFIX = "mcp_at_"
REFRESH_PREFIX = "mcp_rt_"
CODE_PREFIX = "mcp_ac_"

CODE_TTL_SECONDS = 60
# Housekeeping leaves recently expired rows alone: an exchange that loaded one
# just before it expired must still find its grant.
CLEANUP_GRACE_SECONDS = 300
KNOWN_PATS_MAX = 1000
CONSENT_TTL_SECONDS = 600
MAX_REDIRECT_URIS = 5
MAX_CLIENT_NAME = 100
MAX_STATE = 1024

LOOPBACK_HOSTS = ("localhost", "127.0.0.1", "::1")
_CHALLENGE_RE = re.compile(r"\A[A-Za-z0-9_-]{43}\Z")


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def _new_secret(prefix: str) -> str:
    return prefix + secrets.token_urlsafe(32)


def _access_tag(key: bytes, body: str) -> str:
    return hmac.new(key, body.encode(), hashlib.sha256).hexdigest()[:32]


def clean_name(name: str | None) -> str:
    text = "".join(c for c in (name or "") if c.isprintable()).strip()
    return text[:MAX_CLIENT_NAME] or "Unnamed client"


# --- redirect URI policy -----------------------------------------------------


def is_loopback(uri: str) -> bool:
    parts = urlsplit(uri)
    return parts.scheme == "http" and parts.hostname in LOOPBACK_HOSTS


def redirect_matches(uri: str, registered: str) -> bool:
    """Exact match; loopback http URIs additionally ignore the port."""
    if uri == registered:
        return True
    if not (is_loopback(uri) and is_loopback(registered)):
        return False
    a, b = urlsplit(uri), urlsplit(registered)
    try:
        a.port, b.port  # noqa: B018 — a junk port raises
    except ValueError:
        return False
    return (
        "@" not in a.netloc
        and not a.fragment
        and (a.hostname, a.path, a.query) == (b.hostname, b.path, b.query)
    )


class Client(OAuthClientInformationFull):
    """A public client. ``verified_host`` is set for metadata-document clients,
    whose name really is published by that host."""

    verified_host: str | None = None

    def validate_redirect_uri(self, redirect_uri: AnyUrl | None) -> AnyUrl:
        if redirect_uri is not None and any(
            redirect_matches(str(redirect_uri), str(r)) for r in self.redirect_uris or []
        ):
            return redirect_uri
        raise InvalidRedirectUriError("redirect_uri is missing or not registered")


def _client(client_id: str, name: str, uris: list[str], host: str | None = None) -> Client:
    return Client(
        client_id=client_id,
        client_name=clean_name(name),
        redirect_uris=uris,
        token_endpoint_auth_method="none",
        grant_types=GRANT_TYPES,
        scope=" ".join(SCOPES),
        verified_host=host,
    )


class Code(AuthorizationCode):
    grant_id: int


class Refresh(RefreshToken):
    grant_id: int


class Access(AccessToken):
    grant_id: int | None = None


# --- provider ----------------------------------------------------------------

_GRANT_COLUMNS = (
    "g.id AS grant_id, g.user_id, g.client_id, g.scopes, g.resource,"
    " (g.revoked_at IS NOT NULL OR g.expires_at <= now()) AS dead"
)


async def _revoke_grant(conn, grant_id: int) -> None:
    await conn.execute(
        "UPDATE oauth_grants SET revoked_at = COALESCE(revoked_at, now())"
        " WHERE id = %s",
        (grant_id,),
    )


async def _is_active(conn, user_id: int) -> bool:
    user = await users.load_for_auth(conn, uid=user_id)
    return user is not None and user.status == "active"


class Provider:
    """The SDK's OAuthAuthorizationServerProvider over Postgres."""

    def __init__(self, settings):
        self.settings = settings
        # Domain-separated from the JWT key: a consent blob is not a session.
        self._consent_key = hmac.new(
            settings.jwt_secret.encode(), b"mcp-consent", hashlib.sha256
        ).digest()
        self._access_key = hmac.new(
            settings.jwt_secret.encode(), b"mcp-access", hashlib.sha256
        ).digest()

    def new_access_token(self) -> str:
        body = _new_secret(ACCESS_PREFIX)
        return f"{body}.{_access_tag(self._access_key, body)}"

    def minted_access_token(self, token: str) -> bool:
        """Whether this server issued the string, without asking the database
        (which alone says whether it is still valid)."""
        body, _, tag = token.rpartition(".")
        return (
            token.isascii() and body.startswith(ACCESS_PREFIX)
            and hmac.compare_digest(tag, _access_tag(self._access_key, body))
        )

    def _allowed_redirect(self, uri: str) -> bool:
        return any(
            redirect_matches(uri, allowed)
            for allowed in self.settings.mcp_redirect_uri_list
        )

    # -- clients

    async def get_client(self, client_id: str) -> Client | None:
        if "\x00" in client_id:
            return None
        if client_id.startswith("https://"):
            doc = await cimd.fetch(client_id, self.settings.mcp_cimd_host_list)
            if doc is None:
                return None
            uris = [u for u in doc["redirect_uris"] if self._allowed_redirect(u)]
            if not uris:
                return None
            return _client(client_id, doc["client_name"], uris,
                           urlsplit(client_id).hostname)
        async with get_pool().connection() as conn:
            cur = await conn.execute(
                "SELECT client_name, redirect_uris FROM oauth_clients"
                " WHERE client_id = %s",
                (client_id,),
            )
            row = await cur.fetchone()
        if row is None:
            return None
        return _client(client_id, row["client_name"], row["redirect_uris"])

    async def register_client(self, client_info: OAuthClientInformationFull) -> None:
        """Store a DCR client. Mutates ``client_info``: the SDK echoes it back
        as the response, and RFC 7591 lets the server replace metadata."""
        uris = [str(u) for u in client_info.redirect_uris or []]
        if not 0 < len(uris) <= MAX_REDIRECT_URIS or not all(
            len(u) <= 500 and self._allowed_redirect(u) for u in uris
        ):
            raise RegistrationError(
                "invalid_redirect_uri", "redirect_uri is not allowed by this server"
            )
        client_info.token_endpoint_auth_method = "none"
        client_info.client_secret = None
        client_info.client_secret_expires_at = None
        client_info.grant_types = GRANT_TYPES
        client_info.response_types = ["code"]
        client_info.scope = " ".join(SCOPES)
        client_info.client_name = clean_name(client_info.client_name)

        async with get_pool().connection() as conn, conn.transaction():
            # Serialise so concurrent registrations cannot exceed the ceiling.
            await conn.execute("LOCK TABLE oauth_clients IN EXCLUSIVE MODE")
            cur = await conn.execute("SELECT count(*) AS n FROM oauth_clients")
            excess = (await cur.fetchone())["n"] - self.settings.mcp_max_clients + 1
            if excess > 0:
                # Make room from the oldest clients no user currently trusts.
                cur = await conn.execute(
                    "DELETE FROM oauth_clients WHERE client_id IN ("
                    " SELECT c.client_id FROM oauth_clients c WHERE NOT EXISTS ("
                    "  SELECT 1 FROM oauth_grants g WHERE g.client_id = c.client_id"
                    "   AND g.revoked_at IS NULL AND g.expires_at > now())"
                    " ORDER BY c.created_at LIMIT %s)",
                    (excess,),
                )
                full = cur.rowcount < excess
            else:
                full = False
            if not full:
                await conn.execute(
                    "INSERT INTO oauth_clients (client_id, client_name, redirect_uris)"
                    " VALUES (%s, %s, CAST(%s AS jsonb))",
                    (client_info.client_id, client_info.client_name, json.dumps(uris)),
                )
        # The SDK's error types are frozen dataclasses: raised inside a context
        # manager they fail on traceback assignment, so raise out here.
        if full:
            raise RegistrationError(
                "invalid_client_metadata", "client registration limit reached"
            )

    # -- authorization request -> consent -> code

    def consent_url(self, client_id: str, params: AuthorizationParams) -> str:
        blob = jwt.encode(
            {
                "exp": int(time.time()) + CONSENT_TTL_SECONDS,
                "cid": client_id,
                "uri": str(params.redirect_uri),
                "st": params.state,
                "cc": params.code_challenge,
            },
            self._consent_key,
            algorithm="HS256",
        )
        return f"{self.settings.mcp_public_url}/oauth/consent?request={blob}"

    def read_consent(self, blob: str) -> dict | None:
        try:
            return jwt.decode(blob, self._consent_key, algorithms=["HS256"],
                              options={"require": ["exp"]})
        except jwt.PyJWTError:
            return None

    def accepts_resource(self, resource: str) -> bool:
        parts = urlsplit(resource.removesuffix("/"))
        normalized = parts._replace(
            scheme=parts.scheme.lower(), netloc=parts.netloc.lower()
        ).geturl()
        return normalized == self.settings.mcp_resource_url

    async def authorize(self, client: Client, params: AuthorizationParams) -> str:
        if not params.redirect_uri_provided_explicitly:
            raise AuthorizeError("invalid_request", "redirect_uri is required")
        if params.resource and not self.accepts_resource(params.resource):
            raise AuthorizeError("invalid_target", "unknown resource")
        if not _CHALLENGE_RE.match(params.code_challenge):
            raise AuthorizeError("invalid_request", "code_challenge is not an S256 challenge")
        if params.state and len(params.state) > MAX_STATE:
            raise AuthorizeError("invalid_request", "state is too long")
        return self.consent_url(client.client_id, params)

    async def issue_code(self, conn, user_id: int, request: dict) -> str:
        """Record the user's consent and return the authorization code."""
        code = _new_secret(CODE_PREFIX)
        async with conn.transaction():
            # Housekeeping, bounded by being reachable only with a password:
            # expired tokens, then grants that can never produce one again.
            await conn.execute(
                "DELETE FROM oauth_tokens"
                " WHERE expires_at <= now() - make_interval(secs => %s)",
                (CLEANUP_GRACE_SECONDS,),
            )
            await conn.execute(
                "DELETE FROM oauth_grants g"
                " WHERE g.expires_at <= now() - make_interval(secs => %s) OR ("
                " NOT EXISTS (SELECT 1 FROM oauth_tokens t WHERE t.grant_id = g.id)"
                " AND NOT EXISTS (SELECT 1 FROM oauth_codes c WHERE c.grant_id = g.id"
                "   AND c.expires_at > now() - make_interval(secs => %s)))",
                (CLEANUP_GRACE_SECONDS, CLEANUP_GRACE_SECONDS),
            )
            cur = await conn.execute(
                "INSERT INTO oauth_grants (user_id, client_id, scopes, resource,"
                " expires_at) VALUES (%s, %s, %s, %s,"
                " now() + make_interval(secs => %s)) RETURNING id",
                (user_id, request["cid"], " ".join(SCOPES),
                 self.settings.mcp_resource_url,
                 self.settings.mcp_grant_ttl_seconds),
            )
            grant_id = (await cur.fetchone())["id"]
            await conn.execute(
                "INSERT INTO oauth_codes (code_hash, grant_id, redirect_uri,"
                " code_challenge, expires_at) VALUES (%s, %s, %s, %s,"
                " now() + make_interval(secs => %s))",
                (_hash(code), grant_id, request["uri"], request["cc"],
                 CODE_TTL_SECONDS),
            )
        return code

    # -- code exchange

    async def load_authorization_code(self, client, authorization_code: str) -> Code | None:
        async with get_pool().connection() as conn:
            cur = await conn.execute(
                f"SELECT {_GRANT_COLUMNS}, c.redirect_uri, c.code_challenge,"
                " extract(epoch FROM c.expires_at) AS exp, c.used_at"
                " FROM oauth_codes c JOIN oauth_grants g ON g.id = c.grant_id"
                " WHERE c.code_hash = %s",
                (_hash(authorization_code),),
            )
            row = await cur.fetchone()
            if row is None or row["client_id"] != client.client_id:
                return None
            if row["used_at"] is not None:
                await _revoke_grant(conn, row["grant_id"])
                return None
        if row["dead"]:
            return None
        return Code(
            code=authorization_code,
            grant_id=row["grant_id"],
            scopes=row["scopes"].split(),
            expires_at=float(row["exp"]),
            client_id=row["client_id"],
            code_challenge=row["code_challenge"],
            redirect_uri=row["redirect_uri"],
            redirect_uri_provided_explicitly=True,
            resource=row["resource"],
            subject=str(row["user_id"]),
        )

    async def exchange_authorization_code(self, client, authorization_code: Code) -> OAuthToken:
        return await self._redeem(
            "UPDATE oauth_codes SET used_at = now()"
            " WHERE code_hash = %s AND used_at IS NULL",
            authorization_code.code, authorization_code,
        )

    # -- refresh

    async def load_refresh_token(self, client, refresh_token: str) -> Refresh | None:
        async with get_pool().connection() as conn:
            cur = await conn.execute(
                f"SELECT {_GRANT_COLUMNS}, t.used_at,"
                " extract(epoch FROM t.expires_at)::bigint AS exp"
                " FROM oauth_tokens t JOIN oauth_grants g ON g.id = t.grant_id"
                " WHERE t.token_hash = %s AND t.kind = 'refresh'",
                (_hash(refresh_token),),
            )
            row = await cur.fetchone()
            if row is None or row["client_id"] != client.client_id:
                return None
            if row["used_at"] is not None:
                await _revoke_grant(conn, row["grant_id"])
                return None
            if row["dead"] or row["resource"] != self.settings.mcp_resource_url:
                return None
            if not await _is_active(conn, row["user_id"]):
                return None
        return Refresh(
            token=refresh_token,
            grant_id=row["grant_id"],
            client_id=row["client_id"],
            scopes=row["scopes"].split(),
            expires_at=row["exp"],
            resource=row["resource"],
            subject=str(row["user_id"]),
        )

    async def exchange_refresh_token(self, client, refresh_token: Refresh,
                                     scopes: list[str]) -> OAuthToken:
        return await self._redeem(
            "UPDATE oauth_tokens SET used_at = now()"
            " WHERE token_hash = %s AND used_at IS NULL",
            refresh_token.token, refresh_token,
        )

    async def _redeem(self, mark_used: str, secret: str, credential) -> OAuthToken:
        """Consume a code or refresh token and mint the next token pair. The
        conditional UPDATE decides races: the loser counts as a replay."""
        settings = self.settings
        access, refresh = self.new_access_token(), _new_secret(REFRESH_PREFIX)
        async with get_pool().connection() as conn:
            active = await _is_active(conn, int(credential.subject))
            won = False
            async with conn.transaction():
                if active:
                    cur = await conn.execute(mark_used, (_hash(secret),))
                    won = cur.rowcount == 1
                if won:
                    for value, kind, ttl in (
                        (access, "access", settings.mcp_access_token_ttl_seconds),
                        (refresh, "refresh", settings.mcp_refresh_token_ttl_seconds),
                    ):
                        await conn.execute(
                            "INSERT INTO oauth_tokens (token_hash, grant_id, kind,"
                            " expires_at) VALUES (%s, %s, %s,"
                            " now() + make_interval(secs => %s))",
                            (_hash(value), credential.grant_id, kind, ttl),
                        )
            if active and not won:
                await _revoke_grant(conn, credential.grant_id)
        if not won:  # raised outside the context managers, see register_client
            raise TokenError(
                "invalid_grant", "already used" if active else "account is not active"
            )
        return OAuthToken(
            access_token=access,
            refresh_token=refresh,
            expires_in=settings.mcp_access_token_ttl_seconds,
            scope=" ".join(credential.scopes),
        )

    # -- access tokens and revocation

    async def load_access_token(self, token: str) -> Access | None:
        if not self.minted_access_token(token):
            return None
        async with get_pool().connection() as conn:
            cur = await conn.execute(
                f"SELECT {_GRANT_COLUMNS},"
                " extract(epoch FROM t.expires_at)::bigint AS exp"
                " FROM oauth_tokens t JOIN oauth_grants g ON g.id = t.grant_id"
                " WHERE t.token_hash = %s AND t.kind = 'access'"
                " AND t.expires_at > now()",
                (_hash(token),),
            )
            row = await cur.fetchone()
            if row is None or row["dead"] or not await _is_active(conn, row["user_id"]):
                return None
        return Access(
            token=token,
            grant_id=row["grant_id"],
            client_id=row["client_id"],
            scopes=row["scopes"].split(),
            expires_at=row["exp"],
            resource=row["resource"],
            subject=str(row["user_id"]),
        )

    async def revoke_token(self, token) -> None:
        async with get_pool().connection() as conn:
            await _revoke_grant(conn, token.grant_id)


class RevocationLookup:
    """What the SDK's revocation handler reads. Unlike the provider's loaders it
    ignores account status and expiry: a suspended user's grant must still be
    revocable, or it would come back on reactivation."""

    def __init__(self, provider: Provider):
        self.revoke_token = provider.revoke_token

    async def _find(self, token: str, kind: str) -> dict | None:
        async with get_pool().connection() as conn:
            cur = await conn.execute(
                "SELECT g.id AS grant_id, g.client_id FROM oauth_tokens t"
                " JOIN oauth_grants g ON g.id = t.grant_id"
                " WHERE t.token_hash = %s AND t.kind = %s",
                (_hash(token), kind),
            )
            return await cur.fetchone()

    async def load_access_token(self, token: str) -> Access | None:
        row = await self._find(token, "access")
        return row and Access(token=token, scopes=[], **row)

    async def load_refresh_token(self, client, token: str) -> Refresh | None:
        row = await self._find(token, "refresh")
        return row and Refresh(token=token, scopes=[], **row)


class McpTokenVerifier:
    """Bearer check for /mcp: an OAuth access token, or a Personal Access Token
    (for clients that send a fixed header, e.g. Claude Code). JWTs are not
    accepted here."""

    def __init__(self, provider: Provider):
        self.provider = provider
        # Hashes of PATs that have verified in this process (LRU by insertion).
        self._known_pats: dict[str, None] = {}

    def is_genuine(self, token: str) -> bool:
        """Known to be a real credential without a database query."""
        if security.is_pat(token):
            return security.hash_pat(token) in self._known_pats
        return self.provider.minted_access_token(token)

    async def verify_token(self, token: str) -> AccessToken | None:
        if "\x00" in token:
            return None
        if not security.is_pat(token):
            return await self.provider.load_access_token(token)
        settings = self.provider.settings
        async with get_pool().connection() as conn:
            user = await tokens.authenticate_pat(
                conn, token,
                last_used_throttle_seconds=settings.pat_last_used_throttle_seconds,
            )
        if user is None or user.status != "active":
            return None
        digest = security.hash_pat(token)
        self._known_pats.pop(digest, None)
        if len(self._known_pats) >= KNOWN_PATS_MAX:
            self._known_pats.pop(next(iter(self._known_pats)))
        self._known_pats[digest] = None
        return AccessToken(
            token=token, client_id="pat", scopes=[SCOPE],
            resource=settings.mcp_resource_url, subject=str(user.id),
        )
