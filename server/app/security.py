import base64
import hashlib
import hmac
import secrets
import time

import jwt

# Claims every token this server issues, and therefore every token it accepts,
# must carry. decode_token() passes these to PyJWT's `require` option so a
# hand-rolled token missing one is rejected rather than treated as immortal.
REQUIRED_CLAIMS = ("exp", "iat", "sub")


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    iters = 240000
    dk = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, iters)
    return f"pbkdf2_sha256${iters}${salt.hex()}${dk.hex()}"


def verify_password(password: str, stored: str) -> bool:
    try:
        _, iters, salt_hex, hash_hex = stored.split("$")
    except ValueError:
        return False
    dk = hashlib.pbkdf2_hmac("sha256", password.encode(), bytes.fromhex(salt_hex), int(iters))
    return hmac.compare_digest(dk.hex(), hash_hex)


def effective_admin_hash(settings) -> str:
    if settings.admin_password_hash:
        return settings.admin_password_hash
    return hash_password(settings.admin_password)


def create_token(username: str, settings, *, uid: int | None = None,
                 role: str | None = None, epoch: int = 0) -> str:
    """HS256 access token for `username`.

    `uid`/`role` ride along as convenience claims (clients, log correlation),
    but authorisation NEVER trusts them: tokens live up to 7 days, so
    deps.current_user reloads the account from the database on every request
    and enforces the CURRENT role/status (docs/STACK.md §5). A token without
    `uid` (pre-B2 mint) is still resolvable via `sub`.

    The three claims below are exactly security.REQUIRED_CLAIMS — a test pins
    the two together, so dropping one from the payload cannot silently make
    every issued token undecodable.
    """
    now = int(time.time())
    payload = {"sub": username, "iat": now, "exp": now + settings.jwt_ttl_seconds}
    if uid is not None:
        payload["uid"] = uid
    if role is not None:
        payload["role"] = role
    if epoch:
        # Only after a password reset; an absent claim means epoch 0, so tokens
        # issued before the claim existed stay valid.
        payload["ver"] = epoch
    return jwt.encode(payload, settings.jwt_secret, algorithm=settings.jwt_alg)


# --- Personal Access Tokens (B8a) -------------------------------------------
#
# A PAT is an opaque, per-user, revocable API credential for external clients
# (scripts/curl). It is NOT a JWT and is never trusted for role/status: it only
# selects a user row, which deps.current_user then re-verifies like any JWT.
#
# Format: "pat_" + base64url(32 random bytes) — 256 bits of entropy, so the
# at-rest verifier is a plain SHA-256, not a slow password KDF. A per-request
# PBKDF2 would make every authenticated call needlessly expensive, and 256-bit
# random input is not brute-forceable the way a human password is. The token is
# stored hashed; only a short prefix (for display) and the hash are persisted.

PAT_PREFIX = "pat_"
# Enough to identify a token in the UI without revealing useful secret material.
PAT_DISPLAY_PREFIX_LEN = 12


def is_pat(token: str) -> bool:
    """Whether a bearer value is a Personal Access Token (vs a JWT). Both share
    the `Authorization: Bearer` header; the prefix disambiguates them."""
    return token.startswith(PAT_PREFIX)


def hash_pat(token: str) -> str:
    """SHA-256 hex of a PAT. Constant-time *comparison* is done by the caller
    with hmac.compare_digest; hashing itself need not be a slow KDF."""
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def generate_pat() -> tuple[str, str, str]:
    """Mint a new PAT: (full_token, token_prefix, token_hash).

    The full token is returned to the caller exactly once (the create response);
    only `token_prefix` and `token_hash` are ever written to the database.
    """
    token = PAT_PREFIX + base64.urlsafe_b64encode(secrets.token_bytes(32)).rstrip(b"=").decode(
        "ascii"
    )
    prefix = token[:PAT_DISPLAY_PREFIX_LEN]
    return token, prefix, hash_pat(token)


def decode_token(token: str, settings) -> dict:
    """Verify signature AND require the claims create_token always issues.

    Without `require`, PyJWT happily decodes a token that carries no `exp` at
    all — an immortal credential, which contradicts the documented "tokens
    live up to 7 days" (docs/STACK.md §5). `uid` and `role` are deliberately
    NOT required: pre-B2 tokens lack them, and authorisation never trusts them
    anyway (users.load_for_auth reloads the account from the database).
    """
    return jwt.decode(
        token,
        settings.jwt_secret,
        algorithms=[settings.jwt_alg],
        options={"require": list(REQUIRED_CLAIMS)},
    )
