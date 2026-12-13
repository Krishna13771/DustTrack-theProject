"""One-off database setup, run by the Kubernetes Job "db-setup" (Argo CD PreSync hook) before the
backend starts:

  1. Make sure the application role and database exist. If the app role can already log in,
     nothing else is needed. Otherwise the RDS master user (RDS-managed secret) creates or updates
     the role "dusttrack_app" and the database "dusttrack" owned by it (no rds_superuser).
  2. Create the schema (idempotent, same code as the backend).
  3. Optional: copy the old SQLite database (MIGRATE_SQLITE_PATH) into PostgreSQL once.
     Existing rows are kept (ON CONFLICT DO NOTHING); a row in schema_migrations prevents a re-run.

    python -m dusttrack_backend.dbsetup
Environment: DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD, DB_SSLROOTCERT,
MASTER_USERNAME, MASTER_PASSWORD (only needed the first time), MIGRATE_SQLITE_PATH (optional).
Never prints a password.
"""

from __future__ import annotations

import json
import logging
import os
import sqlite3
import sys
import time

import psycopg
from psycopg import sql
from psycopg.types.json import Jsonb

from .repositories.postgres import Database, conninfo

log = logging.getLogger("dbsetup")
MIGRATION_NAME = "sqlite-import"


def env(name: str, default: str | None = None) -> str:
    value = os.environ.get(name, default)
    if value is None or value == "":
        raise SystemExit(f"missing environment variable {name}")
    return value


def app_params() -> dict:
    return conninfo(env("DB_HOST"), int(env("DB_PORT", "5432")), env("DB_NAME", "dusttrack"), env("DB_USER", "dusttrack_app"),
                    env("DB_PASSWORD"), os.environ.get("DB_SSLROOTCERT") or None, "dusttrack-dbsetup")


def wait_for_server(params: dict, attempts: int = 30) -> None:
    """The server may still be starting (fresh platform): retry the TCP/TLS connection, not the login."""
    for i in range(1, attempts + 1):
        try:
            psycopg.connect(**params).close()
            return
        except psycopg.OperationalError as exc:
            message = str(exc)
            if "password authentication failed" in message or "does not exist" in message:
                return  # the server answers; the login itself is handled by the caller
            log.info("database not reachable yet (%d/%d): %s", i, attempts, message.splitlines()[0])
            time.sleep(10)
    raise SystemExit("database not reachable")


def ensure_role_and_database() -> None:
    params = app_params()
    wait_for_server(params)
    try:
        psycopg.connect(**params).close()
        log.info("app role %s can log in to %s - nothing to create", params["user"], params["dbname"])
        return
    except psycopg.OperationalError as exc:
        log.info("app login not possible yet (%s) - creating role/database with the RDS master user",
                 str(exc).splitlines()[0])

    master = conninfo(params["host"], params["port"], "postgres", env("MASTER_USERNAME"), env("MASTER_PASSWORD"),
                      params.get("sslrootcert"), "dusttrack-dbsetup")
    role, dbname, password = params["user"], params["dbname"], params["password"]
    with psycopg.connect(**master, autocommit=True) as conn:
        exists = conn.execute("SELECT 1 FROM pg_roles WHERE rolname = %s", (role,)).fetchone()
        verb = "ALTER" if exists else "CREATE"
        conn.execute(sql.SQL(verb + " ROLE {} WITH LOGIN PASSWORD {}").format(sql.Identifier(role), sql.Literal(password)))
        log.info("%s role %s", "updated" if exists else "created", role)
        # PostgreSQL 16+: the creator must be able to SET ROLE to the new owner.
        conn.execute(sql.SQL("GRANT {} TO CURRENT_USER").format(sql.Identifier(role)))
        if not conn.execute("SELECT 1 FROM pg_database WHERE datname = %s", (dbname,)).fetchone():
            conn.execute(sql.SQL("CREATE DATABASE {} OWNER {}").format(sql.Identifier(dbname), sql.Identifier(role)))
            log.info("created database %s owned by %s", dbname, role)
        conn.execute(sql.SQL("REVOKE ALL ON DATABASE {} FROM PUBLIC").format(sql.Identifier(dbname)))
    psycopg.connect(**params).close()
    log.info("app role %s can log in to %s", role, dbname)


def _ts(value):
    return value or None  # ISO strings; PostgreSQL parses them into TIMESTAMPTZ


def _json(value):
    return Jsonb(json.loads(value)) if value else None


def migrate_sqlite(db: Database, path: str) -> None:
    if not os.path.exists(path):
        log.info("no SQLite file at %s - nothing to migrate", path)
        return
    with db.connect() as conn:
        if conn.execute("SELECT 1 FROM schema_migrations WHERE name = %s", (MIGRATION_NAME,)).fetchone():
            log.info("SQLite data already migrated - skipping")
            return
    src = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    src.row_factory = sqlite3.Row
    counts = {}
    with db.connect() as conn:  # one transaction: all rows or none
        rows = src.execute("SELECT * FROM users").fetchall()
        for r in rows:
            conn.execute("""INSERT INTO users (id, username, display_name, role, password_hash)
                            VALUES (%s, %s, %s, %s, %s) ON CONFLICT DO NOTHING""",
                         (r["id"], r["username"], r["display_name"], r["role"], r["password_hash"]))
        counts["users"] = len(rows)
        rows = src.execute("SELECT * FROM segments").fetchall()
        for r in rows:
            conn.execute("""INSERT INTO segments (id, name, ward, road_category, length_km, latitude, longitude, coordinates, description)
                            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s) ON CONFLICT DO NOTHING""",
                         (r["id"], r["name"], r["ward"], r["road_category"], r["length_km"], r["latitude"], r["longitude"],
                          _json(r["coordinates"]), r["description"]))
        counts["segments"] = len(rows)
        rows = src.execute("SELECT * FROM uploads").fetchall()
        for r in rows:
            conn.execute("""INSERT INTO uploads (id, owner_id, content_type, image_key, status, created_at, expires_at, size_bytes, sha256)
                            VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s) ON CONFLICT DO NOTHING""",
                         (r["id"], r["owner_id"], r["content_type"], r["image_key"], r["status"], _ts(r["created_at"]),
                          _ts(r["expires_at"]), r["size_bytes"], r["sha256"]))
        counts["uploads"] = len(rows)
        rows = src.execute("SELECT * FROM inspections").fetchall()
        for r in rows:
            conn.execute(
                """INSERT INTO inspections (id, segment_id, inspector_id, upload_id, image_key, image_content_type, status,
                       notes, inspector_dust_rating, latitude, longitude, attempts, failure_code, failure_reason,
                       ai_severity, ai_assessment, review_severity, review, created_at, updated_at)
                   VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
                   ON CONFLICT DO NOTHING""",
                (r["id"], r["segment_id"], r["inspector_id"], r["upload_id"], r["image_key"], r["image_content_type"],
                 r["status"], r["notes"], r["inspector_dust_rating"], r["latitude"], r["longitude"], r["attempts"],
                 r["failure_code"], r["failure_reason"], r["ai_severity"], _json(r["ai_assessment"]),
                 r["review_severity"], _json(r["review"]), _ts(r["created_at"]), _ts(r["updated_at"])))
        counts["inspections"] = len(rows)
        details = ", ".join(f"{k}={v}" for k, v in counts.items())
        conn.execute("INSERT INTO schema_migrations (name, details) VALUES (%s, %s)", (MIGRATION_NAME, details))
    src.close()
    log.info("migrated SQLite -> PostgreSQL: %s", details)
    with db.connect() as conn:
        totals = {t: conn.execute(f"SELECT COUNT(*) AS n FROM {t}").fetchone()["n"]  # noqa: S608 (fixed names)
                  for t in ("users", "segments", "uploads", "inspections")}
    log.info("rows now in PostgreSQL: %s", ", ".join(f"{k}={v}" for k, v in totals.items()))


def main() -> int:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s", stream=sys.stdout)
    ensure_role_and_database()
    db = Database(app_params(), min_size=1, max_size=1)
    db.initialize()
    path = os.environ.get("MIGRATE_SQLITE_PATH", "")
    if path:
        migrate_sqlite(db, path)
    db.close()
    log.info("database setup complete")
    return 0


if __name__ == "__main__":
    sys.exit(main())
