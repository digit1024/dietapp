import re
from functools import lru_cache
from typing import Literal
from urllib.parse import urlsplit

from pydantic import Field, SecretStr, field_validator, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict

# db_schema is interpolated into DDL and into the libpq `options` string, so it
# must be a plain SQL identifier. This regex is the injection guard; values are
# additionally quoted with psycopg.sql.Identifier where possible.
#
# Anchored with \A/\Z, NOT ^/$: in Python `$` also matches immediately before a
# single trailing newline, so "dietapp\n" would pass. Every DDL site quotes the
# identifier, so that is not an SQL-injection hole — but alembic/env.py
# interpolates it UNQUOTED into the libpq startup options string
# (`-csearch_path=dietapp\n,public`), where a newline is a token separator and
# would silently drop `public` off the migration search_path. That matters
# exactly when a DBA installed pg_trgm/unaccent there (docs/DEPLOY.md §2). The
# threat is a stray newline in a generated .env, so it is rejected, not
# silently stripped: an operator should find out their value is malformed.
SQL_IDENTIFIER_RE = re.compile(r"\A[A-Za-z_][A-Za-z0-9_]*\Z")


class Settings(BaseSettings):
    model_config = SettingsConfigDict(
        env_file=".env", env_file_encoding="utf-8", extra="ignore",
        # A failed validation would otherwise print the values, passwords included.
        hide_input_in_errors=True,
    )

    # Postgres DSN in URL form, e.g.
    #   postgresql://dietapp:secret@localhost:5432/dietapp
    # Read from the conventional DATABASE_URL env var (pydantic-settings maps
    # the field name case-insensitively). The dev-insecure default below only
    # exists so a fresh checkout boots against the compose `db` service.
    database_url: str = "postgresql://dietapp:secret@localhost:5432/dietapp"

    # Every object the app creates (tables, indexes, functions, alembic_version)
    # lives in this schema via search_path — production shares a Postgres
    # instance with another project and must never collide with it or write to
    # `public`. `public` stays on the runtime search_path *after* the app schema
    # solely so pg_trgm/unaccent helpers resolve wherever the DBA installed
    # them; the app never creates anything there.
    db_schema: str = "dietapp"

    # psycopg_pool sizing. max_size caps concurrent checked-out connections;
    # requests beyond that queue (up to the pool timeout) instead of failing.
    db_pool_min_size: int = 2
    db_pool_max_size: int = 10

    # Per-connection statement_timeout in milliseconds (0 disables). On the
    # shared production instance this stops a runaway query from hogging the
    # server. Migrations run on their own connection without this limit.
    db_statement_timeout_ms: int = 30_000

    static_dir: str = "./static"

    jwt_secret: str = "dev-insecure-secret"
    jwt_alg: str = "HS256"
    jwt_ttl_seconds: int = 60 * 60 * 24 * 7

    admin_user: str = "admin"
    admin_password: str = "dev-admin-password"
    admin_password_hash: str = ""

    # Per-client-IP sliding window. The counters live in this process, which is
    # fine for the single-container deployment; see deps.py.
    # P6c: every rate ceiling carries ge=1 — a 0 budget would NOT "disable"
    # the limiter, it would silently block EVERY request in that class, so an
    # invalid value must fail startup instead (docs/STACK.md §5 limiter notes).
    rate_limit_max: int = Field(default=300, ge=1)
    rate_limit_window_seconds: int = Field(default=900, ge=1)
    login_rate_limit_max: int = Field(default=10, ge=1)

    # FAILED-login budget per username over the same window, in addition to
    # the per-IP budget above: a targeted brute force against one account is
    # slowed even when the attacker rotates source IPs. Counts failures only;
    # a successful login clears the counter (see deps.LOGIN_FAIL_LIMITER).
    login_fail_throttle_max: int = Field(default=10, ge=1)

    # Personal Access Tokens (B8a): revocable, never-expiring credentials for
    # external API clients. A user may hold at most this many ACTIVE (not
    # revoked) tokens; the cap bounds a pilot of the per-request PAT lookup and
    # the one-time mint response. Minting requires the current password and is
    # additionally throttled per user over rate_limit_window_seconds.
    pat_max_per_user: int = 20
    pat_create_rate_max: int = Field(default=10, ge=1)
    # Self-service account deletion (POST /me/delete): per-user ATTEMPT budget
    # over rate_limit_window_seconds. Every attempt runs a PBKDF2 check, and a
    # stolen session must not get to guess the password through this route.
    account_delete_rate_max: int = Field(default=5, ge=1)
    # last_used_at is updated at most this often per token. The update is a
    # single conditional UPDATE, so a burst of calls cannot hammer the row.
    pat_last_used_throttle_seconds: int = 300

    # Self-service registration (POST /api/v1/register) is scaffolded but
    # DISABLED by default: while false the route answers 404 like any unknown
    # path. This env value is only the STARTUP DEFAULT: migration 0006 seeds
    # app_runtime_flags.registration_enabled from it once, and after that a
    # persisted admin override (POST /api/v1/admin/registration) WINS across
    # restarts — so flipping this variable alone will not re-enable registration
    # on a deployment whose override has since been written. See
    # docs/REGISTRATION.md for the intended end-state flow and the captcha /
    # email-confirmation extension points that must be implemented before this
    # is ever turned on for a public deployment.
    registration_enabled: bool = False
    # Whether a self-registered account is usable at once ("automatic") or waits
    # for an admin ("manual"). Like registration_enabled this is only the default:
    # a mode stored through the admin panel wins.
    registration_approval: Literal["automatic", "manual"] = "manual"
    # Sign-up abuse limits, over a sliding 24 hours. Per IP (IPv6: per /64) only
    # CREATED accounts count, so a typo does not use one up. The daily cap counts
    # every new account on the server and is the backstop against many addresses.
    register_per_ip_max: int = Field(default=5, ge=1)
    register_daily_max: int = Field(default=50, ge=1)

    # Outgoing mail (docs/EMAIL.md). Any SMTP provider; nothing is sent while
    # smtp_host is empty. TLS is mandatory and always verified.
    smtp_host: str = ""
    smtp_port: int = Field(default=587, ge=1, le=65535)
    smtp_tls: Literal["starttls", "implicit"] = "starttls"
    smtp_username: str = ""
    smtp_password: SecretStr = SecretStr("")
    mail_from_address: str = ""
    mail_from_name: str = "Diet Tracker"
    # The public origin, for the link in a mail's footer. Never from a header.
    public_base_url: str = ""
    # Sign-up needs a working email address, proven with a code.
    email_verification_required: bool = False
    # Caps over a sliding 24 hours. The daily one must stay below the provider's
    # limit; sign-ups may use two thirds of it, so resets keep working.
    mail_daily_max: int = Field(default=90, ge=3)
    mail_per_address_max: int = Field(default=5, ge=1)
    mail_per_ip_max: int = Field(default=10, ge=1)
    # Accounts whose address is never confirmed are deleted after this long.
    unconfirmed_account_hours: int = Field(default=24, ge=1)

    # First-run onboarding (docs/ONBOARDING.md). The gate is a CLIENT redirect
    # keyed on users.onboarding_completed_at; the server does not block other
    # endpoints. This flag only tells the client whether to apply the redirect
    # (GET /me/profile exposes it as onboarding.required), so an operator can
    # disable the gate if the flow misbehaves without losing any stored data.
    onboarding_required: bool = True

    # B4 private-recipe quota. A user's `users.max_private_recipes` overrides
    # this when non-null; otherwise this instance-wide default applies. It is
    # a storage quota, not a feature gate: 500 reusable personal templates is
    # far beyond normal use while still bounding a single account.
    max_private_recipes_default: int = 500

    # /docs, /redoc and /openapi.json. These are unauthenticated, and the
    # generated spec is a map of the whole API including the admin surface —
    # which is a deliberate trade (docs/DEPLOY.md §9): the paths are
    # conventional and every one of them still needs a DB-verified admin token,
    # while publishing the spec is what lets the admin-route allowlist test pin
    # the surface from OUTSIDE the app. What must never be published is a
    # DISABLED feature, so a flag-gated route is stripped from the schema while
    # its flag is off regardless of this setting. Set false to remove the whole
    # interactive surface on a public deployment.
    docs_enabled: bool = True

    # Comma-separated list of allowed cross-origin hosts, e.g.
    # "http://localhost:5173". Empty (the default) allows no cross-origin
    # requests at all — the web client is served same-origin from static_dir.
    cors_origins: str = ""

    # OFF P2 (D4): per-deployment EXTENSIONS/overrides of the user-language →
    # implied-market map used by the OFF-aware search and barcode endpoints.
    # JSON, e.g. LANG_MARKET_MAP={"cs":"CZ","is":"IS","tr":null}. Entries merge
    # OVER the code defaults (app.off_rules.LANG_MARKET); an explicit null
    # removes a default pairing (that language then ranks world-wide, like
    # en). Rolling out a new market (plan §6 P5) is adding its entry here —
    # never a code change. Keys/values are case-normalised by the validator.
    lang_market_map: dict[str, str | None] = {}

    # OFF P2 (N2): per-user budget of POST /foods/scan-miss over
    # rate_limit_window_seconds. Scan misses are a legitimate high-frequency
    # signal (every unknown barcode logs one), so this is deliberately loose
    # — it exists to stop a scripted flood, not to throttle honest shopping.
    scan_miss_rate_max: int = Field(default=30, ge=1)

    # P6a (custom foods): per-user budget of POST /foods over
    # RATE_LIMIT_WINDOW_SECONDS (write-amplifier guard, the scan-miss pattern)
    # and the instance default for the PER-USER custom-food quota — the quota
    # reuses the template mechanism (users.max_private_recipes override when
    # non-null, else this default; docs/STACK.md §4 Foods).
    custom_food_rate_max: int = Field(default=20, ge=1)
    max_custom_foods_default: int = 500
    # Meals one account may store, about ten a day for more than five years.
    max_meals_per_user: int = Field(default=20_000, ge=1)
    # P6c (F-1 hardening): per-user budget for template DEFINITION writes
    # (POST/PUT /templates) over RATE_LIMIT_WINDOW_SECONDS — the adversarial
    # probe's informational finding closed before it was needed. Logging a
    # template to the diary (POST /templates/{id}/log) is a MEAL write and
    # rides the meal-path budget, not this one.
    template_write_rate_max: int = Field(default=30, ge=1)

    # Remote MCP server at /mcp with its own OAuth 2.1 authorization server
    # (docs/MCP.md). OFF by default: while false none of those routes exist.
    mcp_enabled: bool = False
    # Public origin clients use, e.g. https://diet.example.com. It is the OAuth
    # issuer and the base of the MCP resource identifier, and is NEVER derived
    # from request headers. Required when mcp_enabled.
    mcp_public_url: str = ""
    # Redirect URIs a client may use (comma-separated, exact match). Loopback
    # http entries match any port (RFC 8252 §7.3).
    mcp_redirect_uris: str = (
        "https://claude.ai/api/mcp/auth_callback,"
        "http://localhost/callback,http://127.0.0.1/callback"
    )
    # Hosts whose Client ID Metadata Documents the server will fetch
    # (comma-separated). Empty disables CIMD; clients then use DCR.
    mcp_cimd_hosts: str = "claude.ai"
    mcp_access_token_ttl_seconds: int = Field(default=3600, ge=60)
    # Each refresh token's lifetime; rotation issues a fresh one.
    mcp_refresh_token_ttl_seconds: int = Field(default=30 * 86400, ge=60)
    # Absolute lifetime of one user consent, after which sign-in is required.
    mcp_grant_ttl_seconds: int = Field(default=90 * 86400, ge=60)
    # Ceiling on stored dynamically registered clients, and the per-IP
    # registration budget over rate_limit_window_seconds.
    mcp_max_clients: int = Field(default=200, ge=1)
    mcp_register_rate_max: int = Field(default=20, ge=1)
    # Per-IP budget of FAILED or unauthenticated /mcp requests over the window.
    mcp_auth_fail_rate_max: int = Field(default=30, ge=1)

    @field_validator("db_schema")
    @classmethod
    def _validate_db_schema(cls, v: str) -> str:
        if not SQL_IDENTIFIER_RE.match(v):
            raise ValueError(
                "db_schema must be a plain SQL identifier matching"
                " [A-Za-z_][A-Za-z0-9_]* with no surrounding whitespace"
            )
        return v

    @field_validator("lang_market_map")
    @classmethod
    def _normalize_lang_market(cls, v: dict) -> dict:
        # Keys lower-case, market codes upper-case, blank -> absent (null in
        # the JSON explicitly removes the default pairing). Malformed values
        # (non-string, odd types) fail at startup with pydantic's own message
        # rather than corrupting a request path.
        out: dict[str, str | None] = {}
        for key, value in v.items():
            lang = str(key).strip().lower()
            if not lang:
                raise ValueError("lang_market_map keys must be non-empty language codes")
            if value is None:
                out[lang] = None
            elif isinstance(value, str) and value.strip():
                out[lang] = value.strip().upper()
            else:
                raise ValueError(
                    "lang_market_map values must be country codes or null"
                )
        return out

    @model_validator(mode="after")
    def _validate_mcp(self):
        if not self.mcp_enabled:
            return self
        url = urlsplit(self.mcp_public_url.rstrip("/"))
        local = url.hostname in ("localhost", "127.0.0.1")
        if (
            not url.hostname
            or not (url.scheme == "https" or (url.scheme == "http" and local))
            or url.path or url.query or url.fragment or "@" in url.netloc
        ):
            raise ValueError(
                "mcp_public_url must be an https origin without a path, e.g."
                " https://diet.example.com (http only for localhost)"
            )
        self.mcp_public_url = f"{url.scheme}://{url.netloc.lower()}"
        return self

    @model_validator(mode="after")
    def _validate_mail(self):
        used = self.smtp_host or self.smtp_username or self.mail_from_address
        if not used and not self.email_verification_required:
            return self
        problems = []
        if not self.smtp_host:
            problems.append("SMTP_HOST is empty")
        if bool(self.smtp_username) != bool(self.smtp_password.get_secret_value()):
            problems.append("SMTP_USERNAME and SMTP_PASSWORD belong together")
        if not re.fullmatch(r"[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+",
                            self.mail_from_address):
            problems.append("MAIL_FROM_ADDRESS is not an email address")
        if any(not c.isprintable() for c in self.mail_from_name):
            problems.append("MAIL_FROM_NAME has control characters")
        url = urlsplit(self.public_base_url.rstrip("/"))
        local = url.hostname in ("localhost", "127.0.0.1")
        if (
            not url.hostname
            or not (url.scheme == "https" or (url.scheme == "http" and local))
            or url.path or url.query or url.fragment or "@" in url.netloc
        ):
            problems.append("PUBLIC_BASE_URL must be an https origin without a path")
        if problems:
            raise ValueError("mail settings are incomplete: " + "; ".join(problems))
        self.public_base_url = f"{url.scheme}://{url.netloc.lower()}"
        return self

    @property
    def mail_enabled(self) -> bool:
        return bool(self.smtp_host)

    @property
    def mcp_resource_url(self) -> str:
        return f"{self.mcp_public_url}/mcp"

    @property
    def mcp_redirect_uri_list(self) -> list[str]:
        return [u.strip() for u in self.mcp_redirect_uris.split(",") if u.strip()]

    @property
    def mcp_cimd_host_list(self) -> list[str]:
        return [h.strip().lower() for h in self.mcp_cimd_hosts.split(",") if h.strip()]

    @property
    def lang_market(self) -> dict[str, str | None]:
        """Effective D4 map: code defaults overlaid by the env JSON."""
        # Deferred import, same exception class as __version__ above:
        # off_rules is pure stdlib (no FastAPI/psycopg/DB), so this cannot
        # create an import cycle on the request path.
        from .off_rules import LANG_MARKET

        return {**LANG_MARKET, **self.lang_market_map}

    @property
    def version(self) -> str:
        from . import __version__

        return __version__

    @property
    def cors_origin_list(self) -> list[str]:
        return [o.strip() for o in self.cors_origins.split(",") if o.strip()]


@lru_cache
def get_settings() -> Settings:
    return Settings()
