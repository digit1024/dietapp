#!/bin/sh
# Container entrypoint: run uvicorn behind an EXPLICIT proxy-header trust
# boundary (docs/DEPLOY.md §8).
#
# WHY THIS FILE EXISTS. uvicorn's defaults are proxy_headers=True with
# forwarded_allow_ips="127.0.0.1,::1". Its ProxyHeadersMiddleware then
# rewrites scope["client"] from X-Forwarded-For *before* the application ever
# sees the request, so app/deps._client_ip — which correctly reads the socket
# peer and never the header — is handed a client-chosen address. With the port
# published directly (the default compose topology, no reverse proxy in front)
# that lets any caller rotate X-Forwarded-For and pick its own rate-limit
# bucket: the per-IP login budget and the global budget both stop working, and
# a password spray is unlimited.
#
# So forwarded headers are IGNORED unless the operator opts in AND names the
# proxy allowed to send them. Getting it wrong is safe in one direction only:
#   * behind a real proxy but left at the default  -> every request shares the
#     proxy's single rate-limit bucket (over-throttling, no bypass), and logs
#     show the proxy's address instead of the client's;
#   * exposed directly with TRUST_PROXY_HEADERS=true -> the bypass above.
set -eu

HOST="${UVICORN_HOST:-0.0.0.0}"
PORT="${UVICORN_PORT:-8000}"

if [ "${TRUST_PROXY_HEADERS:-false}" = "true" ]; then
    # Refuse to start rather than fall back on uvicorn's own default: passing an
    # empty --forwarded-allow-ips silently means "127.0.0.1,::1" to uvicorn,
    # which is exactly the spoofable configuration this script exists to avoid.
    if [ -z "${FORWARDED_ALLOW_IPS:-}" ]; then
        echo "TRUST_PROXY_HEADERS=true requires FORWARDED_ALLOW_IPS to name the" >&2
        echo "reverse proxy allowed to send X-Forwarded-For (docs/DEPLOY.md §8)." >&2
        exit 1
    fi
    # "*" makes uvicorn believe the LEFTMOST X-Forwarded-For entry, which is the
    # one the client wrote. A network of any size works; "everyone" never does.
    case ",$(printf '%s' "$FORWARDED_ALLOW_IPS" | tr -d ' \t')," in
        *",*,"*|*"/0,"*)
            echo "FORWARDED_ALLOW_IPS must name the proxy, not everyone" >&2
            echo "(docs/DEPLOY.md §8)." >&2
            exit 1 ;;
    esac
    exec uvicorn app.main:app --host "$HOST" --port "$PORT" \
        --proxy-headers --forwarded-allow-ips "$FORWARDED_ALLOW_IPS"
fi

exec uvicorn app.main:app --host "$HOST" --port "$PORT" --no-proxy-headers
