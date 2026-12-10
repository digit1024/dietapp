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
                 role: str | None = None) -> str:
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
    return jwt.encode(payload, settings.jwt_secret, algorithm=settings.jwt_alg)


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
