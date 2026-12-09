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
from conftest import ADMIN_PASSWORD, ADMIN_USER, reset_db, sample_meal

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


async def _auth_headers(aclient) -> dict:
    r = await aclient.post(
        "/api/v1/login", json={"username": ADMIN_USER, "password": ADMIN_PASSWORD}
    )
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
