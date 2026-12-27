#!/bin/sh
# Offline compatibility gate. All requests use test clients and synthetic data.
set -eu
cd "$(dirname "$0")/.."
backend_python=${BACKEND_PYTHON:-.venv/bin/python}
cloud_python=${CLOUD_PYTHON:-private/mcp-venv/bin/python}
if [ -n "${HEALTHSYNC_UPSTREAM_REF:-}" ]; then
    "$backend_python" scripts/check_upstream_core.py "$HEALTHSYNC_UPSTREAM_REF"
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HEALTHBRIDGE_CONTRACT_OUTPUT="$work/current-swift.json"
sh scripts/verify_swift.sh
test -s "$HEALTHBRIDGE_CONTRACT_OUTPUT"
"$backend_python" -m pytest -q Tests/backend scripts/test_cloudflare_snapshot.py
"$cloud_python" -m pytest -q cloudrun/health-sync-api
"$backend_python" scripts/prepare_cloudrun_context.py "$work/context"
"$cloud_python" - "$work/context" <<'PY'
import sys
from pathlib import Path
from fastapi.testclient import TestClient

context = Path(sys.argv[1])
sys.path.insert(0, str(context))
from app import Settings, create_app

settings = Settings("https://example.invalid", "synthetic", "u" * 43, "r" * 43)
with TestClient(create_app(settings)) as client:
    assert client.get("/health").json() == {"ok": True}
    assert client.get("/docs").status_code == 404
    assert client.get("/api/agent/metrics").status_code == 401
print("Packaged backend health and access checks passed")
PY
