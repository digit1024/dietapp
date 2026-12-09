import pathlib

import pytest

# The static dir must contain a built Flutter web bundle for these to pass;
# before the first `flutter build web` it holds only a .gitkeep, so skip.
STATIC = pathlib.Path(__file__).resolve().parents[1] / "static"

needs_web = pytest.mark.skipif(
    not (STATIC / "index.html").is_file(), reason="web not built"
)
needs_static_dir = pytest.mark.skipif(
    not STATIC.is_dir(), reason="static dir absent, SPA routes not mounted"
)


@needs_web
def test_root_serves_app(client):
    r = client.get("/")
    assert r.status_code == 200
    assert "text/html" in r.headers["content-type"]
    assert r.headers["cache-control"] == "no-store"


@needs_web
def test_deeplink_falls_back_to_index(client):
    r = client.get("/today")  # SPA path -> index.html, not 404
    assert r.status_code == 200
    assert "<html" in r.text.lower()


def test_api_not_shadowed_by_spa(client):
    # Proves the catch-all never answers for /api/v1 — auth runs instead.
    r = client.get("/api/v1/meals")
    assert r.status_code == 401
    assert r.json()["error"]["code"] == "unauthorized"


def test_docs_not_shadowed_by_spa(client):
    assert client.get("/docs").status_code == 200
    assert client.get("/openapi.json").status_code == 200


@needs_static_dir
def test_path_traversal_is_blocked(client):
    # /.gitkeep proves the file-serving branch is live, so the results below
    # come from the is_relative_to(root) guard rather than from a dead branch.
    assert client.get("/.gitkeep").status_code == 200
    for path in (
        "/../requirements.txt",
        "/%2e%2e/requirements.txt",
        "/..%2frequirements.txt",
        "/%2e%2e/%2e%2e/etc/passwd",
        "/app/config.py",
    ):
        r = client.get(path)
        # The invariant is that the out-of-root target is NEVER served. With a
        # built web bundle the SPA fallback answers unknown paths with
        # index.html (200 — same contract test_deeplink_falls_back_to_index
        # pins down); with an empty static dir the result is the 404 envelope.
        if r.status_code == 200:
            assert "text/html" in r.headers["content-type"], path
            for marker in ("fastapi>=", "pydantic_settings", "root:"):
                assert marker not in r.text, path
        else:
            assert r.status_code == 404, path
            assert "error" in r.json()


def test_security_headers_on_every_response(client):
    for path in ("/healthz", "/api/v1/meals", "/docs"):
        r = client.get(path)
        assert r.headers["x-content-type-options"] == "nosniff", path
        assert r.headers["x-frame-options"] == "DENY", path
        assert r.headers["referrer-policy"] == "no-referrer", path


def test_api_responses_are_not_cached(client):
    assert client.get("/healthz").headers["cache-control"] == "no-store"
    assert client.get("/api/v1/meals").headers["cache-control"] == "no-store"


def test_cors_rejects_unlisted_origin_by_default(client):
    # The default CORS_ORIGINS is empty, so no cross-origin allow header is sent.
    r = client.get("/healthz", headers={"Origin": "https://evil.example"})
    assert "access-control-allow-origin" not in r.headers
