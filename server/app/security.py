import hashlib
import hmac
import secrets
import time

import jwt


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
    """
    now = int(time.time())
    payload = {"sub": username, "iat": now, "exp": now + settings.jwt_ttl_seconds}
    if uid is not None:
        payload["uid"] = uid
    if role is not None:
        payload["role"] = role
    return jwt.encode(payload, settings.jwt_secret, algorithm=settings.jwt_alg)


def decode_token(token: str, settings) -> dict:
    return jwt.decode(token, settings.jwt_secret, algorithms=[settings.jwt_alg])
