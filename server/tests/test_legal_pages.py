"""The public pages Google Play links to (app/routers/legal.py)."""

import re

import pytest
from conftest import SERVER
from fastapi.testclient import TestClient

from app.config import get_settings
from app.main import create_app

PAGES = {"/privacy": "Diet Tracker: privacy policy",
         "/delete-account": "Delete your Diet Tracker account"}


@pytest.mark.parametrize("path,title", PAGES.items())
def test_page_is_public_html(client, path, title):
    r = client.get(path)  # no Authorization header
    assert r.status_code == 200
    assert r.headers["content-type"] == "text/html; charset=utf-8"
    assert f"<title>{title}</title>" in r.text
    assert r.headers["cache-control"] == "no-cache"
    head = client.head(path)
    assert head.status_code == 200 and head.content == b""


@pytest.mark.parametrize("path", PAGES)
def test_security_headers_allow_the_page_to_render(client, path):
    r = client.get(path)
    assert r.headers["x-content-type-options"] == "nosniff"
    assert r.headers["x-frame-options"] == "DENY"
    # The style sheet is inline: a CSP added later must allow for that.
    assert "content-security-policy" not in r.headers
    assert "<style>" in r.text
    # Self-contained: no script and nothing fetched from anywhere.
    assert not re.search(r"<script|<img|<link|<iframe|\bsrc=|@import|url\(", r.text)


def test_pages_link_to_each_other_by_public_path(client):
    assert 'href="/delete-account"' in client.get("/privacy").text
    assert 'href="/privacy"' in client.get("/delete-account").text


@pytest.mark.parametrize("bundle", ["built", "empty", "missing"])
def test_served_whatever_the_state_of_the_web_bundle(tmp_path, monkeypatch, bundle):
    """With a bundle, the SPA catch-all would answer unknown paths with
    index.html; the pages must win. Without one they must still be there."""
    static = tmp_path / "static"
    if bundle != "missing":
        static.mkdir()
    if bundle == "built":
        (static / "index.html").write_text("<html>SPA</html>")
    patched = get_settings().model_copy(update={"static_dir": str(static)})
    monkeypatch.setattr("app.main.get_settings", lambda: patched)
    c = TestClient(create_app())  # no lifespan: the pages need no database
    for path, title in PAGES.items():
        r = c.get(path)
        assert r.status_code == 200 and title in r.text, path
    spa = c.get("/today")
    assert (spa.text == "<html>SPA</html>") == (bundle == "built")


def test_pages_are_inside_what_the_image_copies():
    """The image gets `COPY app ./app` minus .dockerignore."""
    assert (SERVER / "app" / "legal" / "privacy.html").is_file()
    assert (SERVER / "app" / "legal" / "delete-account.html").is_file()
    assert "COPY app ./app" in (SERVER / "Dockerfile").read_text()
    ignored = (SERVER / ".dockerignore").read_text()
    assert "html" not in ignored and "legal" not in ignored
