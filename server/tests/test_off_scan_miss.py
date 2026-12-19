"""P2 scan-miss capture — POST /api/v1/foods/scan-miss (N2).

The offline catalogue will never cover everything; the miss log is how the
next import cycle learns what to fetch. Contract: auth required; body
{code} validated by the SHARED off_rules barcode rule (422 on junk); the
market column derived from the caller's language (D4); the row carries NO
user linkage at all (schema-pinned); response 202 + bare {} (repo style:
bare domain objects, and there is nothing to return); per-user rate limit
so a buggy client loop cannot turn every scan into a write. Retention:
scripts/off/07_prune_misses.sh (90-day, P5 schedules it).
"""

import pytest
from conftest import create_user, set_preference, sync_conn

from app.config import get_settings
from app.security import create_token

GOOD = "5901234567890"


def _user(client, username, language=None):
    create_user(username)
    if language is not None:
        set_preference(username, language=language)
    with sync_conn() as conn:
        uid = conn.execute(
            "SELECT id FROM users WHERE username = %s", (username,)
        ).fetchone()["id"]
    return {"Authorization": "Bearer " + create_token(
        username, get_settings(), uid=uid
    )}


def _misses(code=None):
    with sync_conn() as conn:
        if code is None:
            return conn.execute("SELECT * FROM scan_misses").fetchall()
        return conn.execute(
            "SELECT * FROM scan_misses WHERE code = %s", (code,)
        ).fetchall()


def test_scan_miss_requires_auth(client):
    assert client.post("/api/v1/foods/scan-miss", json={"code": GOOD}).status_code == 401


def test_scan_miss_stores_code_market_and_nothing_else(client):
    alicja = _user(client, "missalicja", "pl")
    r = client.post("/api/v1/foods/scan-miss", json={"code": GOOD}, headers=alicja)
    assert r.status_code == 202
    assert r.json() == {}  # bare object, nothing to return (repo style)
    rows = _misses(GOOD)
    assert len(rows) == 1
    row = rows[0]
    assert row["code"] == GOOD
    assert row["derived_market"] == "PL"  # D4: language pl -> market PL
    assert row["created_at"].tzinfo is not None

    # NO user linkage is stored — anywhere. The table columns are the whole
    # privacy contract of N2 (admin-aggregate-only, 90-day TTL).
    with sync_conn() as conn:
        cols = {
            r["column_name"] for r in conn.execute(
                "SELECT column_name FROM information_schema.columns"
                " WHERE table_name = 'scan_misses'"
            ).fetchall()
        }
    assert cols == {"id", "code", "derived_market", "created_at"}


@pytest.mark.parametrize("lang, market", [
    ("en", None),    # world user: no implied market
    ("uk", "UA"),    # the D4 quirk: uk = Ukrainian -> Ukraine
    ("nb", "NO"),    # bokmal shares the Norwegian market
    ("de", "DE"),
    ("zz", None),    # unmapped language: no fabricated market
])
def test_market_derivation_per_language(client, lang, market):
    username = f"miss{lang}"
    headers = _user(client, username, lang)
    code = f"590{hash(lang) % 10**10:010d}"
    r = client.post("/api/v1/foods/scan-miss", json={"code": code}, headers=headers)
    assert r.status_code == 202, r.text
    rows = _misses(code)
    assert len(rows) == 1 and rows[0]["derived_market"] == market


def test_repeat_is_signal_plain_insert(client):
    """No dedupe/upsert: two captures of the same code are TWO rows — the
    admin aggregate counts repeats, that is the whole point of the table."""
    headers = _user(client, "missrepeat", "pl")
    for _ in range(2):
        assert client.post("/api/v1/foods/scan-miss",
                           json={"code": GOOD}, headers=headers).status_code == 202
    assert len(_misses(GOOD)) == 2


def test_normalization_trims_stored_code(client):
    headers = _user(client, "misstrim", "pl")
    r = client.post("/api/v1/foods/scan-miss", json={"code": f"  {GOOD}\n"},
                    headers=headers)
    assert r.status_code == 202
    assert len(_misses(GOOD)) == 1  # stored normalized, padding not kept


@pytest.mark.parametrize("bad", [
    {"code": "00000000"},          # N9 all-zero
    {"code": "000000000063"},      # N9 < 8 significant digits
    {"code": "1234567"},           # below EAN-8
    {"code": "123456789012345"},   # above GTIN-14
    {"code": "590123456789a"},     # non-digit
    {"code": ""},                  # empty (model min_length)
    {"code": None},                # null
    {"nope": GOOD},                # field missing
    {"code": GOOD, "user": 7},     # extra keys rejected, never stored
])
def test_invalid_bodies_422_nothing_stored(client, bad):
    headers = _user(client, "missjunk", "pl")
    r = client.post("/api/v1/foods/scan-miss", json=bad, headers=headers)
    assert r.status_code == 422, (bad, r.text)
    assert r.json()["error"]["code"] == "validation_error"
    assert _misses() == []


def test_limited_per_user_not_globally(client, monkeypatch):
    """The scan-miss bucket is per authenticated user: exhausting alice's
    budget cannot lock bob out of logging his misses."""
    import app.routers.foods as foods_router

    patched = get_settings().model_copy(update={"scan_miss_rate_max": 2})
    monkeypatch.setattr(foods_router, "get_settings", lambda: patched)

    alice = _user(client, "missalice", "pl")
    bob = _user(client, "missbob", "pl")
    for i in range(2):
        r = client.post("/api/v1/foods/scan-miss",
                        json={"code": f"590555555{i:04d}"}, headers=alice)
        assert r.status_code == 202, r.text
    r = client.post("/api/v1/foods/scan-miss",
                    json={"code": "5905555559999"}, headers=alice)
    assert r.status_code == 429
    assert r.json()["error"] == {
        "code": "rate_limited", "message": "Too many requests", "details": {},
    }
    # P2 close-out: Retry-After is DERIVED from the limiter window (seconds
    # until the oldest hit leaves it), no longer the pre-P2 constant 60 —
    # a 60 on a 900 s budget told clients to retry 14 minutes too early.
    # The burst ran in well under a second, so the value sits at the top of
    # the window (898–900).
    retry = int(r.headers["Retry-After"])
    window = get_settings().rate_limit_window_seconds
    assert window - 2 <= retry <= window, retry
    assert client.post("/api/v1/foods/scan-miss",
                       json={"code": GOOD}, headers=bob).status_code == 202
    # A throttled (or any) API path never takes the health probe down:
    assert client.get("/healthz").status_code == 200
