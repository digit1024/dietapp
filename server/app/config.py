from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=".env", env_file_encoding="utf-8", extra="ignore")

    sqlite_path: str = "./data/diet.db"
    static_dir: str = "./static"

    jwt_secret: str = "dev-insecure-secret"
    jwt_alg: str = "HS256"
    jwt_ttl_seconds: int = 60 * 60 * 24 * 7

    admin_user: str = "admin"
    admin_password: str = "dev-admin-password"
    admin_password_hash: str = ""

    # Per-client-IP sliding window. The counters live in this process, which is
    # fine for the single-container deployment; see deps.py.
    rate_limit_max: int = 300
    rate_limit_window_seconds: int = 900
    login_rate_limit_max: int = 10

    # Comma-separated list of allowed cross-origin hosts, e.g.
    # "http://localhost:5173". Empty (the default) allows no cross-origin
    # requests at all — the web client is served same-origin from static_dir.
    cors_origins: str = ""

    @property
    def version(self) -> str:
        from . import __version__

        return __version__

    @property
    def cors_origin_list(self) -> list[str]:
        return [o.strip() for o in self.cors_origins.split(",") if o.strip()]


@lru_cache
def get_settings() -> Settings:
    return Settings()
