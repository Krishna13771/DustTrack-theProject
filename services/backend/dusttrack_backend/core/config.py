"""Environment-driven configuration for the backend service.

Every setting can be overridden with an environment variable of the same name
(case-insensitive). Nothing here should ever contain a real secret.
"""

from functools import lru_cache
from typing import Literal

from pydantic import Field, SecretStr, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=None, extra="ignore")

    service_name: str = "dusttrack-backend"
    app_env: str = "eks"
    log_level: str = "INFO"

    # Persistence: Amazon RDS for PostgreSQL (infra/eks/modules/database); photos on a shared
    # file system (Amazon EFS).
    repository_backend: Literal["postgres"] = "postgres"
    storage_backend: Literal["local"] = "local"
    db_host: str = "localhost"
    db_port: int = 5432
    db_name: str = "dusttrack"
    db_user: str = "dusttrack_app"
    db_password: SecretStr = SecretStr("")
    # RDS CA bundle (in the image): TLS with certificate and host-name verification. Empty = TLS without verification.
    db_sslrootcert: str = "/app/rds-ca-bundle.pem"
    db_pool_max: int = Field(default=5, gt=0)  # per pod; db.t4g.micro allows about 80 connections
    upload_dir: str = "/data/uploads"
    seed_demo_data: bool = True

    # Upload rules. 3.75 MB matches the Bedrock Converse per-image limit.
    max_upload_bytes: int = Field(default=3_750_000, gt=0)
    upload_url_ttl_seconds: int = Field(default=900, gt=0)
    max_image_pixels: int = Field(default=40_000_000, gt=0)

    # AI service (internal, never exposed to the browser).
    ai_service_url: str = "http://ai-service:8001"
    ai_service_timeout_seconds: float = Field(default=60.0, gt=0)
    internal_api_token: str | None = None

    # Inspections stuck in PENDING/PROCESSING longer than this at startup are
    # marked FAILED (retryable) so they are never silently lost.
    stale_processing_minutes: int = Field(default=5, gt=0)

    # Authentication: Amazon Cognito user pool (infra/eks/modules/cognito).
    # Region defaults to the prefix of the pool id.
    auth_mode: Literal["cognito"] = "cognito"
    cognito_user_pool_id: str | None = None
    cognito_client_id: str | None = None
    cognito_region: str | None = None

    # Comma-separated list. Empty means no cross-origin access (same-origin via Nginx).
    cors_origins: str = ""

    @field_validator("ai_service_url")
    @classmethod
    def _strip_slash(cls, value: str) -> str:
        return value.rstrip("/")

    @property
    def cors_origin_list(self) -> list[str]:
        return [origin.strip() for origin in self.cors_origins.split(",") if origin.strip()]


@lru_cache
def get_settings() -> Settings:
    return Settings()
