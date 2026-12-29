"""Health Bridge policy around the upstream transaction. No independent record writer."""
from sqlalchemy import String, select, text
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.orm import Mapped, mapped_column

from . import repository
from .models import Base


class DeletionTombstone(Base):
    __tablename__ = "deletion_tombstones"
    workspace_id: Mapped[str] = mapped_column(String(64), primary_key=True)
    device_id: Mapped[str] = mapped_column(String(128), primary_key=True)
    kind: Mapped[str] = mapped_column(String(16), primary_key=True)
    id: Mapped[str] = mapped_column(String(256), primary_key=True)


def protected_upload(db, payload, app_version, workspace_id, *, self_hosted):
    postgres = db.get_bind().dialect.name == "postgresql"
    if postgres:
        # Serialize deletion decisions with concurrent uploads, through upstream commit.
        db.execute(
            text("SELECT pg_advisory_xact_lock(hashtextextended(:scope, 0))"),
            {"scope": f"bridge:{workspace_id}:{payload.device_id}"},
        )
    scope = dict(workspace_id=workspace_id, device_id=payload.device_id)
    filtered = {}
    skipped = 0
    for kind in ("metric", "workout"):
        key = kind + "s"
        records = getattr(payload, key)
        ids = {item.id for item in records}
        removed = {item.id for item in payload.deletions if item.kind == kind} - ids
        insert = pg_insert if postgres else sqlite_insert
        if removed:
            statement = insert(DeletionTombstone.__table__).on_conflict_do_nothing()
            rows = [dict(**scope, kind=kind, id=item) for item in sorted(removed)]
            db.execute(statement, rows)
        if not ids:
            continue
        blocked = set(db.scalars(select(DeletionTombstone.id).filter_by(
            **scope, kind=kind
        ).where(DeletionTombstone.id.in_(ids))))
        if blocked:
            filtered[key] = [item for item in records if item.id not in blocked]
            skipped += len(records) - len(filtered[key])
    result = repository.persist_sync_payload(
        db, payload.model_copy(update=filtered), app_version, workspace_id,
        self_hosted=self_hosted,
    )
    return result.model_copy(update={
        "duplicates": result.duplicates + skipped, "received": result.received + skipped,
    })
