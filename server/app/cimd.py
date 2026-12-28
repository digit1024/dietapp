"""Client ID Metadata Documents: fetch and validate, with SSRF guards.

A CIMD ``client_id`` is an https URL the CLIENT chooses, so fetching it is a
server-side request on an attacker's say-so. Guards: the host must be on the
operator's allowlist (MCP_CIMD_HOSTS), https on the default port, no
credentials or fragment, every resolved address must be public, no redirects,
a short timeout and a size cap. Query strings are refused, so one document has
one cache key. Good documents and failures are cached separately and bounded: a
failure can neither evict nor replace a good document, and a failed refetch
serves the last good one.
"""

import asyncio
import ipaddress
import json
import logging
import socket
import time
from urllib.parse import urlsplit

import httpx

log = logging.getLogger("dietapp.cimd")

MAX_BYTES = 16 * 1024
TIMEOUT_SECONDS = 5.0
CACHE_SECONDS = 3600
FAILURE_CACHE_SECONDS = 60
CACHE_MAX = 100

_good: dict[str, tuple[float, dict]] = {}  # url -> (fresh until, document)
_failed: dict[str, float] = {}  # url -> do not retry before


def clear_cache() -> None:
    _good.clear()
    _failed.clear()


def _remember(cache: dict, url: str, value) -> None:
    cache.pop(url, None)
    if len(cache) >= CACHE_MAX:
        cache.pop(next(iter(cache)))
    cache[url] = value


def allowed_url(url: str, hosts: list[str]) -> bool:
    # printable ASCII only: anything else is not a URL httpx will accept
    if not (url.isascii() and url.isprintable()) or " " in url or "?" in url:
        return False
    try:
        parts = urlsplit(url)
        port = parts.port
    except ValueError:
        return False
    return (
        len(url) <= 500
        and parts.scheme == "https"
        and parts.netloc == parts.hostname  # no userinfo, port or odd casing
        and parts.hostname in hosts
        and port is None
        and parts.path not in ("", "/")
        and not parts.fragment
    )


async def _resolves_publicly(host: str) -> bool:
    try:
        infos = await asyncio.get_running_loop().getaddrinfo(
            host, 443, type=socket.SOCK_STREAM
        )
    except OSError:
        return False
    return bool(infos) and all(
        ipaddress.ip_address(info[4][0]).is_global for info in infos
    )


async def _download(url: str) -> bytes | None:
    async with httpx.AsyncClient(timeout=TIMEOUT_SECONDS, follow_redirects=False,
                                 trust_env=False) as client:
        async with client.stream("GET", url, headers={"Accept": "application/json"}) as r:
            if r.status_code != 200:
                return None
            body = bytearray()
            async for chunk in r.aiter_bytes():
                body.extend(chunk)
                if len(body) > MAX_BYTES:
                    return None
            return bytes(body)


def parse_document(url: str, body: bytes) -> dict | None:
    """``{client_name, redirect_uris}`` from a valid document, else None."""
    try:
        doc = json.loads(body)
    except (ValueError, RecursionError):
        return None
    if not isinstance(doc, dict) or doc.get("client_id") != url:
        return None
    name, uris = doc.get("client_name"), doc.get("redirect_uris")
    if not isinstance(name, str) or not name.strip():
        return None
    if not isinstance(uris, list) or not all(isinstance(u, str) for u in uris):
        return None
    # Only public clients: no client keys are verified here.
    if doc.get("token_endpoint_auth_method", "none") != "none":
        return None
    return {"client_name": name, "redirect_uris": uris}


async def fetch(url: str, hosts: list[str]) -> dict | None:
    if not allowed_url(url, hosts):
        return None
    now = time.monotonic()
    good = _good.get(url)
    stale = good[1] if good else None
    if good and good[0] > now:
        return stale
    if _failed.get(url, 0) > now:
        return stale
    result = None
    try:
        async with asyncio.timeout(TIMEOUT_SECONDS):
            if await _resolves_publicly(urlsplit(url).hostname):
                body = await _download(url)
                result = None if body is None else parse_document(url, body)
    except (httpx.HTTPError, httpx.InvalidURL, TimeoutError) as exc:
        log.warning("client metadata fetch failed: %s", type(exc).__name__)
    if result is None:
        _remember(_failed, url, now + FAILURE_CACHE_SECONDS)
        return stale
    _failed.pop(url, None)
    _remember(_good, url, (now + CACHE_SECONDS, result))
    return result
