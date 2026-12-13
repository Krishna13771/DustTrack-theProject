"""PostgreSQL (Amazon RDS) implementations of the repository interfaces.

Connections come from a small pool per process (psycopg_pool): each operation borrows one,
commits on success and rolls back on an exception. TLS is required and the server
certificate is verified against the RDS CA bundle (sslmode=verify-full).
Several backend replicas share the database, so the operations that must be atomic use
row-level conditions (UPDATE ... WHERE status IN ...) or a transaction-scoped advisory lock.
"""

from __future__ import annotations

import logging
from contextlib import contextmanager
from dataclasses import replace
from datetime import datetime, timezone

from psycopg.rows import dict_row
from psycopg.types.json import Jsonb
from psycopg_pool import ConnectionPool

from ..models.domain import (
    AIAssessment,
    Inspection,
    InspectionStatus,
    Review,
    RoadCategory,
    Role,
    Segment,
    Severity,
    Upload,
    UploadStatus,
    User,
)

logger = logging.getLogger(__name__)

# Advisory lock keys (any constant bigint, unique per purpose).
SCHEMA_LOCK = 7_301_001
SEGMENT_ID_LOCK = 7_301_002

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    username TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL,
    role TEXT NOT NULL CHECK (role IN ('inspector', 'supervisor')),
    password_hash TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS segments (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    ward TEXT NOT NULL,
    road_category TEXT NOT NULL,
    length_km DOUBLE PRECISION NOT NULL,
    latitude DOUBLE PRECISION NOT NULL,
    longitude DOUBLE PRECISION NOT NULL,
    coordinates JSONB NOT NULL,
    description TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS uploads (
    id TEXT PRIMARY KEY,
    owner_id TEXT NOT NULL REFERENCES users(id),
    content_type TEXT NOT NULL,
    image_key TEXT NOT NULL,
    status TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    size_bytes BIGINT,
    sha256 TEXT
);

CREATE TABLE IF NOT EXISTS inspections (
    id TEXT PRIMARY KEY,
    segment_id TEXT NOT NULL REFERENCES segments(id),
    inspector_id TEXT NOT NULL REFERENCES users(id),
    upload_id TEXT NOT NULL UNIQUE REFERENCES uploads(id),
    image_key TEXT NOT NULL,
    image_content_type TEXT NOT NULL,
    status TEXT NOT NULL,
    notes TEXT NOT NULL DEFAULT '',
    inspector_dust_rating INTEGER,
    latitude DOUBLE PRECISION,
    longitude DOUBLE PRECISION,
    attempts INTEGER NOT NULL DEFAULT 0,
    failure_code TEXT,
    failure_reason TEXT,
    ai_severity TEXT,
    ai_assessment JSONB,
    review_severity TEXT,
    review JSONB,
    created_at TIMESTAMPTZ NOT NULL,
    updated_at TIMESTAMPTZ NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_inspections_status ON inspections(status);
CREATE INDEX IF NOT EXISTS idx_inspections_segment ON inspections(segment_id);
CREATE INDEX IF NOT EXISTS idx_inspections_inspector ON inspections(inspector_id);
CREATE INDEX IF NOT EXISTS idx_inspections_created ON inspections(created_at DESC);

-- One row per one-off data migration (e.g. the SQLite import), so it never runs twice.
CREATE TABLE IF NOT EXISTS schema_migrations (
    name TEXT PRIMARY KEY,
    applied_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    details TEXT NOT NULL DEFAULT ''
);
"""


def _iso(value: datetime | None) -> str | None:
    return value.astimezone(timezone.utc).isoformat() if value else None


def _dt(value: str | None) -> datetime | None:
    return datetime.fromisoformat(value) if value else None


def conninfo(host: str, port: int, dbname: str, user: str, password: str, sslrootcert: str | None,
             application_name: str = "dusttrack-backend") -> dict:
    """Connection keywords: TLS with certificate and host-name verification when a CA bundle is given."""
    params = {"host": host, "port": port, "dbname": dbname, "user": user, "password": password,
              "connect_timeout": 10, "application_name": application_name}
    params.update({"sslmode": "verify-full", "sslrootcert": sslrootcert} if sslrootcert else {"sslmode": "require"})
    return params


class Database:
    def __init__(self, params: dict, *, min_size: int = 1, max_size: int = 5):
        self.params = params
        # open=False: the pool is opened in initialize(), so importing/creating the app never blocks.
        self.pool = ConnectionPool(kwargs={**params, "row_factory": dict_row}, min_size=min_size,
                                   max_size=max_size, max_lifetime=1800, max_idle=300, timeout=15,
                                   check=ConnectionPool.check_connection, open=False, name="dusttrack")

    @contextmanager
    def connect(self):
        with self.pool.connection() as conn:  # commits on success, rolls back on an exception
            yield conn

    def initialize(self) -> None:
        self.pool.open(wait=True, timeout=60)
        with self.connect() as conn:
            # Several replicas may start at once: one creates the schema, the others wait.
            conn.execute("SELECT pg_advisory_xact_lock(%s)", (SCHEMA_LOCK,))
            conn.execute(SCHEMA)
        logger.info("Database ready (%s:%s/%s)", self.params["host"], self.params["port"], self.params["dbname"])

    def ping(self) -> bool:
        with self.connect() as conn:
            conn.execute("SELECT 1").fetchone()
        return True

    def close(self) -> None:
        self.pool.close()


class PostgresUserRepository:
    def __init__(self, db: Database):
        self.db = db

    @staticmethod
    def _row(row) -> User | None:
        if not row:
            return None
        return User(row["id"], row["username"], row["display_name"], Role(row["role"]), row["password_hash"])

    def get_by_username(self, username: str) -> User | None:
        with self.db.connect() as conn:
            return self._row(conn.execute("SELECT * FROM users WHERE username = %s", (username,)).fetchone())

    def get(self, user_id: str) -> User | None:
        with self.db.connect() as conn:
            return self._row(conn.execute("SELECT * FROM users WHERE id = %s", (user_id,)).fetchone())

    def upsert(self, user: User) -> None:
        with self.db.connect() as conn:
            conn.execute(
                """INSERT INTO users (id, username, display_name, role, password_hash) VALUES (%s, %s, %s, %s, %s)
                   ON CONFLICT (id) DO UPDATE SET username = EXCLUDED.username, display_name = EXCLUDED.display_name,
                   role = EXCLUDED.role, password_hash = EXCLUDED.password_hash""",
                (user.id, user.username, user.display_name, user.role.value, user.password_hash),
            )


class PostgresSegmentRepository:
    def __init__(self, db: Database):
        self.db = db

    @staticmethod
    def _row(row) -> Segment | None:
        if not row:
            return None
        return Segment(
            id=row["id"],
            name=row["name"],
            ward=row["ward"],
            road_category=RoadCategory(row["road_category"]),
            length_km=row["length_km"],
            latitude=row["latitude"],
            longitude=row["longitude"],
            coordinates=row["coordinates"],
            description=row["description"],
        )

    @staticmethod
    def _values(s: Segment) -> tuple:
        return (s.id, s.name, s.ward, s.road_category.value, s.length_km, s.latitude, s.longitude,
                Jsonb(s.coordinates), s.description)

    def list(self) -> list[Segment]:
        with self.db.connect() as conn:
            return [self._row(r) for r in conn.execute("SELECT * FROM segments ORDER BY id").fetchall()]

    def get(self, segment_id: str) -> Segment | None:
        with self.db.connect() as conn:
            return self._row(conn.execute("SELECT * FROM segments WHERE id = %s", (segment_id,)).fetchone())

    def upsert(self, s: Segment) -> None:
        with self.db.connect() as conn:
            conn.execute(
                """INSERT INTO segments (id, name, ward, road_category, length_km, latitude, longitude, coordinates, description)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)
                   ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name, ward = EXCLUDED.ward,
                   road_category = EXCLUDED.road_category, length_km = EXCLUDED.length_km, latitude = EXCLUDED.latitude,
                   longitude = EXCLUDED.longitude, coordinates = EXCLUDED.coordinates, description = EXCLUDED.description""",
                self._values(s),
            )

    def count(self) -> int:
        with self.db.connect() as conn:
            return conn.execute("SELECT COUNT(*) AS n FROM segments").fetchone()["n"]

    def create_with_next_id(self, s: Segment) -> Segment | None:
        """Inserts ``s`` under the next free ``SEG-NNN`` id (``s.id`` is ignored).

        Returns None if a road with the same name already exists in the same ward (case-insensitive).
        A transaction-scoped advisory lock serialises concurrent requests (across all replicas), so two
        requests can never get the same id.
        """
        with self.db.connect() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(%s)", (SEGMENT_ID_LOCK,))
            duplicate = conn.execute(
                "SELECT 1 FROM segments WHERE lower(name) = lower(%s) AND lower(ward) = lower(%s)", (s.name, s.ward)
            ).fetchone()
            if duplicate:
                return None
            numbers = [int(r["id"][4:]) for r in conn.execute("SELECT id FROM segments WHERE id LIKE 'SEG-%'").fetchall()
                       if r["id"][4:].isdigit()]
            created = replace(s, id=f"SEG-{max(numbers, default=0) + 1:03d}")
            conn.execute(
                """INSERT INTO segments (id, name, ward, road_category, length_km, latitude, longitude, coordinates, description)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)""",
                self._values(created),
            )
            return created


class PostgresUploadRepository:
    def __init__(self, db: Database):
        self.db = db

    @staticmethod
    def _row(row) -> Upload | None:
        if not row:
            return None
        return Upload(
            id=row["id"],
            owner_id=row["owner_id"],
            content_type=row["content_type"],
            image_key=row["image_key"],
            status=UploadStatus(row["status"]),
            created_at=row["created_at"],
            expires_at=row["expires_at"],
            size_bytes=row["size_bytes"],
            sha256=row["sha256"],
        )

    def create(self, u: Upload) -> None:
        with self.db.connect() as conn:
            conn.execute(
                """INSERT INTO uploads (id, owner_id, content_type, image_key, status, created_at, expires_at)
                   VALUES (%s, %s, %s, %s, %s, %s, %s)""",
                (u.id, u.owner_id, u.content_type, u.image_key, u.status.value, u.created_at, u.expires_at),
            )

    def get(self, upload_id: str) -> Upload | None:
        with self.db.connect() as conn:
            return self._row(conn.execute("SELECT * FROM uploads WHERE id = %s", (upload_id,)).fetchone())

    def mark_uploaded(self, upload_id: str, size_bytes: int, sha256: str) -> None:
        with self.db.connect() as conn:
            conn.execute(
                "UPDATE uploads SET status = %s, size_bytes = %s, sha256 = %s WHERE id = %s",
                (UploadStatus.UPLOADED.value, size_bytes, sha256, upload_id),
            )

    def consume(self, upload_id: str) -> bool:
        with self.db.connect() as conn:
            cur = conn.execute(
                "UPDATE uploads SET status = %s WHERE id = %s AND status = %s",
                (UploadStatus.CONSUMED.value, upload_id, UploadStatus.UPLOADED.value),
            )
            return cur.rowcount == 1


class PostgresInspectionRepository:
    def __init__(self, db: Database):
        self.db = db

    @staticmethod
    def _row(row) -> Inspection | None:
        if not row:
            return None
        assessment = None
        if row["ai_assessment"]:
            data = row["ai_assessment"]
            assessment = AIAssessment(
                severity=Severity(data["severity"]),
                observations=data["observations"],
                recommended_action=data["recommended_action"],
                assessment_confidence=data["assessment_confidence"],
                requires_human_review=data["requires_human_review"],
                model=data["model"],
                provider=data["provider"],
                simulated=data["simulated"],
                assessed_at=_dt(data["assessed_at"]),
                explanation=data.get("explanation", ""),  # absent in records stored before it existed
            )
        review = None
        if row["review"]:
            data = row["review"]
            review = Review(Severity(data["severity"]), data["notes"], data["reviewer_id"], _dt(data["reviewed_at"]))
        return Inspection(
            id=row["id"],
            segment_id=row["segment_id"],
            inspector_id=row["inspector_id"],
            upload_id=row["upload_id"],
            image_key=row["image_key"],
            image_content_type=row["image_content_type"],
            status=InspectionStatus(row["status"]),
            created_at=row["created_at"],
            updated_at=row["updated_at"],
            notes=row["notes"],
            inspector_dust_rating=row["inspector_dust_rating"],
            latitude=row["latitude"],
            longitude=row["longitude"],
            attempts=row["attempts"],
            failure_code=row["failure_code"],
            failure_reason=row["failure_reason"],
            assessment=assessment,
            review=review,
        )

    @staticmethod
    def _values(i: Inspection) -> dict:
        assessment = None
        if i.assessment:
            a = i.assessment
            assessment = Jsonb({
                "severity": a.severity.value,
                "observations": a.observations,
                "recommended_action": a.recommended_action,
                "assessment_confidence": a.assessment_confidence,
                "requires_human_review": a.requires_human_review,
                "model": a.model,
                "provider": a.provider,
                "simulated": a.simulated,
                "assessed_at": _iso(a.assessed_at),
                "explanation": a.explanation,
            })
        review = None
        if i.review:
            review = Jsonb({
                "severity": i.review.severity.value,
                "notes": i.review.notes,
                "reviewer_id": i.review.reviewer_id,
                "reviewed_at": _iso(i.review.reviewed_at),
            })
        return {
            "id": i.id,
            "segment_id": i.segment_id,
            "inspector_id": i.inspector_id,
            "upload_id": i.upload_id,
            "image_key": i.image_key,
            "image_content_type": i.image_content_type,
            "status": i.status.value,
            "notes": i.notes,
            "inspector_dust_rating": i.inspector_dust_rating,
            "latitude": i.latitude,
            "longitude": i.longitude,
            "attempts": i.attempts,
            "failure_code": i.failure_code,
            "failure_reason": i.failure_reason,
            "ai_severity": i.assessment.severity.value if i.assessment else None,
            "ai_assessment": assessment,
            "review_severity": i.review.severity.value if i.review else None,
            "review": review,
            "created_at": i.created_at,
            "updated_at": i.updated_at,
        }

    def create(self, inspection: Inspection) -> None:
        values = self._values(inspection)
        columns = ", ".join(values)
        placeholders = ", ".join(f"%({key})s" for key in values)
        with self.db.connect() as conn:
            conn.execute(f"INSERT INTO inspections ({columns}) VALUES ({placeholders})", values)

    def save(self, inspection: Inspection) -> None:
        values = self._values(inspection)
        assignments = ", ".join(f"{key} = %({key})s" for key in values if key != "id")
        with self.db.connect() as conn:
            conn.execute(f"UPDATE inspections SET {assignments} WHERE id = %(id)s", values)

    def get(self, inspection_id: str) -> Inspection | None:
        with self.db.connect() as conn:
            return self._row(conn.execute("SELECT * FROM inspections WHERE id = %s", (inspection_id,)).fetchone())

    def transition(self, inspection_id: str, from_statuses: set[InspectionStatus], to_status: InspectionStatus) -> bool:
        with self.db.connect() as conn:
            cur = conn.execute(
                "UPDATE inspections SET status = %s, updated_at = %s WHERE id = %s AND status = ANY(%s)",
                (to_status.value, datetime.now(timezone.utc), inspection_id, [s.value for s in from_statuses]),
            )
            return cur.rowcount == 1

    def list(self, *, inspector_id=None, segment_id=None, status=None, severity=None) -> list[Inspection]:
        clauses, params = [], []
        if inspector_id:
            clauses.append("inspector_id = %s")
            params.append(inspector_id)
        if segment_id:
            clauses.append("segment_id = %s")
            params.append(segment_id)
        if status:
            clauses.append("status = %s")
            params.append(status.value)
        if severity:
            # Effective severity: a supervisor review overrides the AI assessment.
            clauses.append("COALESCE(review_severity, ai_severity) = %s")
            params.append(severity.value)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        with self.db.connect() as conn:
            rows = conn.execute(f"SELECT * FROM inspections {where} ORDER BY created_at DESC", params).fetchall()
            return [self._row(r) for r in rows]

    def list_stale(self, statuses: set[InspectionStatus], older_than: datetime) -> list[Inspection]:
        with self.db.connect() as conn:
            rows = conn.execute(
                "SELECT * FROM inspections WHERE status = ANY(%s) AND updated_at < %s",
                ([s.value for s in statuses], older_than),
            ).fetchall()
            return [self._row(r) for r in rows]
