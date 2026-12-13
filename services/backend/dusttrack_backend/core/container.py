"""Builds the object graph from settings. Adapters are chosen here only."""

from dataclasses import dataclass

from ..repositories.postgres import (
    Database,
    PostgresInspectionRepository,
    PostgresSegmentRepository,
    PostgresUploadRepository,
    PostgresUserRepository,
    conninfo,
)
from ..services.ai_client import AIClient
from ..services.cognito_auth import CognitoAuthService
from ..services.inspection_service import InspectionService
from ..services.storage import ImageStorage, LocalImageStorage
from .config import Settings


@dataclass
class Container:
    settings: Settings
    db: Database
    users: PostgresUserRepository
    segments: PostgresSegmentRepository
    uploads: PostgresUploadRepository
    inspections: PostgresInspectionRepository
    storage: ImageStorage
    ai_client: AIClient
    auth: CognitoAuthService
    inspection_service: InspectionService


def build_container(settings: Settings, *, ai_client: AIClient | None = None,
                    storage: ImageStorage | None = None,
                    auth: CognitoAuthService | None = None) -> Container:
    db = Database(conninfo(settings.db_host, settings.db_port, settings.db_name, settings.db_user,
                           settings.db_password.get_secret_value(), settings.db_sslrootcert or None),
                  max_size=settings.db_pool_max)
    users = PostgresUserRepository(db)
    segments = PostgresSegmentRepository(db)
    uploads = PostgresUploadRepository(db)
    inspections = PostgresInspectionRepository(db)
    storage = storage or LocalImageStorage(settings.upload_dir)
    ai_client = ai_client or AIClient(settings.ai_service_url, settings.ai_service_timeout_seconds,
                                      settings.internal_api_token)
    auth = auth or CognitoAuthService(settings, users)
    service = InspectionService(settings, segments, uploads, inspections, storage, ai_client)
    return Container(settings, db, users, segments, uploads, inspections, storage, ai_client, auth, service)
