"""P3 data-vintage endpoint — GET /api/v1/foods/meta.

Contract (docs/STACK.md §4): the newest SWAPPED import_runs row answers as
{import_batch, product_count, loaded_at}; no swapped run -> all three null.
Auth like every other food route. Tests insert import_runs directly (the
05_load pipeline owns writes; this endpoint is read-only).
"""

from conftest import sync_conn


def _seed_run(batch, *, swapped=True, started="2026-12-01T00:00:00+00",
              finished="2026-12-01T01:00:00+00", rows_ready=100):
    with sync_conn() as conn:
        conn.execute(
            "INSERT INTO import_runs (batch, started_at, finished_at,"
            " rows_ready, swapped) VALUES (%s, %s, %s, %s, %s)",
            (batch, started, finished, rows_ready, swapped),
        )


def test_meta_requires_auth(client):
    assert client.get("/api/v1/foods/meta").status_code == 401


def test_meta_without_any_import_is_all_null(client, auth):
    r = client.get("/api/v1/foods/meta", headers=auth)
    assert r.status_code == 200, r.text
    assert r.json() == {
        "import_batch": None, "product_count": None, "loaded_at": None,
    }


def test_meta_answers_the_newest_swapped_run(client, auth):
    _seed_run("off-aaaa1111-20261101", started="2026-11-01T00:00:00+00",
              finished="2026-11-01T02:00:00+00", rows_ready=41)
    _seed_run("off-bbbb2222-20261216", started="2026-12-16T00:00:00+00",
              finished="2026-12-16T03:30:00+00", rows_ready=1204)
    # The newest run overall, but NOT swapped (a load that died before the
    # swap must never masquerade as the live vintage).
    _seed_run("off-cccc3333-20261217", swapped=False,
              started="2026-12-17T00:00:00+00", finished="2026-12-17T00:10:00+00",
              rows_ready=999)
    r = client.get("/api/v1/foods/meta", headers=auth)
    assert r.status_code == 200, r.text
    assert r.json() == {
        "import_batch": "off-bbbb2222-20261216",
        "product_count": 1204,
        "loaded_at": "2026-12-16T03:30:00",  # repo-wide UTC wire format
    }


def test_meta_falls_back_to_started_at_when_unfinished(client, auth):
    # Defensive: swapped without a finished_at timestamp still reports a
    # vintage (COALESCE(finished_at, started_at)).
    with sync_conn() as conn:
        conn.execute(
            "INSERT INTO import_runs (batch, started_at, rows_ready, swapped)"
            " VALUES (%s, %s, %s, %s)",
            ("off-dddd4444-20261210", "2026-12-10T05:06:07+00", 7, True),
        )
    body = client.get("/api/v1/foods/meta", headers=auth).json()
    assert body["import_batch"] == "off-dddd4444-20261210"
    assert body["loaded_at"] == "2026-12-10T05:06:07"
    assert body["product_count"] == 7


def test_meta_static_route_wins_over_the_food_id_path(client, auth):
    """/foods/meta must answer meta, never 422 as a bad {food_id}."""
    r = client.get("/api/v1/foods/meta", headers=auth)
    assert r.status_code == 200 and "import_batch" in r.json()
