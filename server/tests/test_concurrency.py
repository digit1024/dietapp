"""Concurrency regressions for the sqlite3 thread-affinity bug class.

The sqlite3 build served sync `def` handlers through FastAPI's threadpool and
created connections in a sync generator dependency (default
check_same_thread=True). FastAPI could create the connection on one threadpool
worker and run the handler on another, turning a 12-request burst into
`200 500 500 500 … 500 200 500` with
`sqlite3.ProgrammingError: SQLite objects created in a thread can only be used
in that same thread`. TestClient never reproduced it (its blocking portal
serialises requests through one thread), so these tests drive **real
concurrent ASGI requests** via httpx.ASGITransport + asyncio.gather.

With the async psycopg pool the bug class is structurally impossible —
connections are created, used, and returned on the same event loop and never
cross threads — and these tests pin that down.
"""

import asyncio

import httpx
import pytest
from conftest import ADMIN_PASSWORD, ADMIN_USER, create_user, reset_db, sample_meal, sync_conn

from app import aggregate as agg
from app.deps import reset_rate_limits
from app.main import app


@pytest.fixture
async def aclient():
    """Async HTTP client over the app with its real lifespan running.

    Deliberately NOT TestClient: its portal serialises requests, which is
    exactly why the old bug only showed up against a live server.
    """
    reset_rate_limits()
    reset_db()
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as c:
            yield c


async def _auth_headers(aclient, username: str = ADMIN_USER,
                        password: str = ADMIN_PASSWORD) -> dict:
    r = await aclient.post("/api/v1/login", json={"username": username, "password": password})
    assert r.status_code == 200, r.text
    return {"Authorization": "Bearer " + r.json()["access_token"]}


@pytest.mark.anyio
async def test_twelve_concurrent_summaries_all_succeed(aclient):
    # The exact burst that failed on sqlite3 (see module docstring).
    headers = await _auth_headers(aclient)
    url = f"/api/v1/meals/summary/{agg.today()}"
    responses = await asyncio.gather(*(aclient.get(url, headers=headers) for _ in range(12)))
    assert [r.status_code for r in responses] == [200] * 12


@pytest.mark.anyio
async def test_pool_queues_more_concurrent_requests_than_connections(aclient):
    # DB_POOL_MAX_SIZE=4 (conftest): 16 concurrent write+read pairs must all
    # succeed — excess requests queue for a pooled connection instead of
    # failing — and every write must be committed (no lost updates).
    headers = await _auth_headers(aclient)

    async def write_then_read(i: int) -> int:
        r = await aclient.post(
            "/api/v1/meals", headers=headers, json=sample_meal(meal_name=f"Pool {i}")
        )
        assert r.status_code == 201, r.text
        listing = await aclient.get("/api/v1/meals", headers=headers)
        return listing.status_code

    statuses = await asyncio.gather(*(write_then_read(i) for i in range(16)))
    assert list(statuses) == [200] * 16

    body = (await aclient.get("/api/v1/meals?limit=100", headers=headers)).json()
    assert body["total"] == 16


@pytest.mark.anyio
async def test_concurrent_mixed_endpoints_share_the_pool_safely(aclient):
    # Reads, writes, and deletes interleaved across more tasks than pooled
    # connections: no crossed cursors, no connection-in-use errors.
    headers = await _auth_headers(aclient)
    created = await asyncio.gather(*(
        aclient.post("/api/v1/meals", headers=headers,
                     json=sample_meal(meal_name=f"Mix {i}", calories=100 + i))
        for i in range(8)
    ))
    ids = [r.json()["id"] for r in created]
    assert all(r.status_code == 201 for r in created)

    async def touch(meal_id: int):
        got = await aclient.get(f"/api/v1/meals/{meal_id}", headers=headers)
        assert got.status_code == 200
        deleted = await aclient.delete(f"/api/v1/meals/{meal_id}", headers=headers)
        assert deleted.status_code == 204

    await asyncio.gather(*(touch(i) for i in ids))
    body = (await aclient.get("/api/v1/meals", headers=headers)).json()
    assert body["total"] == 0


@pytest.mark.anyio
async def test_two_users_concurrently_never_see_each_others_data(aclient):
    # The pool AND the per-request user scoping under true concurrency: two
    # authenticated users hammer writes/reads/summaries in parallel; neither
    # may ever observe a single meal of the other (no crossed connections,
    # no leaked user_id between requests sharing the event loop).
    alice_id = create_user("alice", "alice-pass-123")
    bob_id = create_user("bob", "bob-pass-1234")
    alice = await _auth_headers(aclient, "alice", "alice-pass-123")
    bob = await _auth_headers(aclient, "bob", "bob-pass-1234")

    async def workload(headers: dict, tag: str) -> None:
        for i in range(6):
            r = await aclient.post(
                "/api/v1/meals", headers=headers,
                json=sample_meal(date=agg.today(), meal_name=f"{tag}-{i}", calories=100 + i),
            )
            assert r.status_code == 201, r.text
            assert "user_id" not in r.json()
        listing = (await aclient.get("/api/v1/meals?limit=100", headers=headers)).json()
        assert listing["total"] == 6
        assert all(m["meal_name"].startswith(tag + "-") for m in listing["items"])
        summary = (
            await aclient.get(f"/api/v1/meals/summary/{agg.today()}", headers=headers)
        ).json()
        assert summary["meal_count"] == 6
        # 100+101+…+105 = 615 — bob's identical-shaped totals must not bleed in.
        assert summary["total_calories"] == 615

    await asyncio.gather(workload(alice, "alice"), workload(bob, "bob"))

    with sync_conn() as conn:
        for user_id, tag in ((alice_id, "alice"), (bob_id, "bob")):
            rows = conn.execute(
                "SELECT meal_name FROM meals WHERE user_id = %s", (user_id,)
            ).fetchall()
            assert len(rows) == 6
            assert all(r["meal_name"].startswith(tag + "-") for r in rows)
