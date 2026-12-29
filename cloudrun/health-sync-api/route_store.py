"""Run official route logic over a scoped in-memory snapshot. PostgreSQL owns all state."""
from datetime import datetime, timezone
import json

from fastapi import HTTPException
from sqlalchemy import DateTime, create_engine, select
from sqlalchemy.orm import Session

from backend import models, repository
from backend.schemas import WorkoutRouteListResponse

TABLES = {
    "route": models.HealthWorkoutRouteRecord.__table__,
    "part": models.HealthWorkoutRoutePartRecord.__table__,
    "receipt": models.HealthWorkoutRouteExportRecord.__table__,
    "deletion": models.HealthWorkoutRouteDeletionExportRecord.__table__,
}


def read_rows(session):
    rows = {}
    for kind, table in TABLES.items():
        for row in session.execute(select(table)).mappings():
            key = json.dumps([row[c.name] for c in table.primary_key], ensure_ascii=False)
            body = dict(row)
            for name, value in body.items():
                if isinstance(value, datetime):
                    body[name] = value.replace(tzinfo=timezone.utc).isoformat()
            rows[kind, key] = body
    return rows


def restore(session, rows):
    for kind, table in TABLES.items():
        batch = []
        for row in rows:
            if row["kind"] != kind:
                continue
            body = dict(row["body"])
            for column in table.c:
                if isinstance(column.type, DateTime) and body[column.name] is not None:
                    body[column.name] = datetime.fromisoformat(body[column.name])
            batch.append(body)
        if batch:
            session.execute(table.insert(), batch)


def apply_part(rows, payload, workspace_id, app_version):
    # Per-request private memory, no files or pooling between requests.
    engine = create_engine("sqlite://", hide_parameters=True)
    try:
        models.Base.metadata.create_all(engine)
        with Session(engine, autoflush=False) as db:
            restore(db, rows)
            before = read_rows(db)
            result = repository.persist_workout_route_part(
                db, payload, workspace_id, app_version, self_hosted=True
            )
            after = read_rows(db)
            remove = [dict(kind=k, key=i) for k, i in before.keys() - after.keys()]
            put = [dict(kind=k, key=i, body=body) for (k, i), body in after.items()
                   if before.get((k, i)) != body]
            return result, remove, put
    finally:
        engine.dispose()


class RouteStorage:
    def persist_workout_route_part(self, db, payload, workspace_id, app_version, *, self_hosted):
        self._owner(workspace_id)
        if not self_hosted:
            raise HTTPException(403, "Workspace unavailable")
        for _ in range(4):
            snapshot = self._rpc("healthbridge_route_snapshot", {
                "p_device": payload.device_id, "p_route": payload.route_id,
                "p_export": str(payload.export_id), "p_deleted": payload.deleted_route_ids,
            })
            result, remove, put = apply_part(snapshot["rows"], payload, workspace_id, app_version)
            if not remove and not put:
                return result
            ack = self._rpc("healthbridge_route_commit", {
                "p_device": payload.device_id, "p_revision": snapshot["revision"],
                "p_remove": remove, "p_put": put,
            })
            if ack.get("ok") is True:
                return result
        raise HTTPException(503, "Route update busy, retry later")

    def list_workout_routes(self, db, *, workspace_id, workout_id, device_id=None):
        self._owner(workspace_id)
        data = self._rpc("healthbridge_route_list", {
            "p_workout": workout_id, "p_device": device_id or None,
        })
        return WorkoutRouteListResponse(
            workspace_id=workspace_id, workout_id=workout_id, items=data["items"]
        )
