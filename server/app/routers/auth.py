import hmac

from fastapi import APIRouter, Depends, HTTPException

from ..config import get_settings
from ..deps import current_user
from ..models import LoginIn, TokenOut
from ..security import create_token, effective_admin_hash, verify_password

router = APIRouter()


def _username_matches(provided: str, expected: str) -> bool:
    # Constant time, and encoded first so a non-ASCII username can't raise.
    return hmac.compare_digest(provided.encode("utf-8"), expected.encode("utf-8"))


@router.post("/login", response_model=TokenOut)
async def login(body: LoginIn) -> TokenOut:
    settings = get_settings()
    # Both checks always run so timing doesn't reveal which one failed.
    ok_user = _username_matches(body.username, settings.admin_user)
    ok_pass = verify_password(body.password, effective_admin_hash(settings))
    if not (ok_user and ok_pass):
        raise HTTPException(
            status_code=401,
            detail={"code": "unauthorized", "message": "Invalid credentials"},
        )
    return TokenOut(
        access_token=create_token(settings.admin_user, settings),
        expires_in=settings.jwt_ttl_seconds,
        user={"username": settings.admin_user},
    )


@router.get("/me")
async def me(user: str = Depends(current_user)):
    return {"username": user}
