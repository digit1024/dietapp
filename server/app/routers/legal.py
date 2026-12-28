"""Public legal pages: GET /privacy and GET /delete-account.

Google Play links to both, so they need stable URLs without a login. The HTML in
``app/legal/`` is the only copy. It is part of the package, so it is in the
Docker image and is served with or without a Flutter web bundle. The router must
be included before the SPA catch-all in ``main.create_app``.
"""

from pathlib import Path

from fastapi import APIRouter
from fastapi.responses import FileResponse

router = APIRouter(include_in_schema=False)

_PAGES = Path(__file__).resolve().parents[1] / "legal"


def _page(name: str) -> FileResponse:
    # Revalidate every time: a changed policy must not be read from a cache.
    return FileResponse(
        _PAGES / name,
        media_type="text/html; charset=utf-8",
        headers={"Cache-Control": "no-cache"},
    )


# HEAD as well as GET: link checkers use it, and FastAPI does not add it.
@router.api_route("/privacy", methods=["GET", "HEAD"])
async def privacy():
    return _page("privacy.html")


@router.api_route("/delete-account", methods=["GET", "HEAD"])
async def delete_account_page():
    return _page("delete-account.html")
