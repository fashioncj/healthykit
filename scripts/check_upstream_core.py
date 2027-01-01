"""Check the integration tree against the exact official commit before release."""
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
# Reviewed integration points. A new upstream file must arrive unchanged by default.
PATCHES = {
    "backend/app.py",  # storage selection and personal token scopes
    "backend/config.py",  # READ_TOKEN
    "backend/alembic/versions/20260605_0004_harden_public_schema_access.py",
    "Tests/backend/test_postgres_ingest.py",  # tombstone regression and fixture cleanup
}
ADDITIONS = {
    "backend/healthbridge.py",
    "backend/alembic/versions/20261018_0006_deletion_tombstones.py",
    "backend/alembic/versions/20261207_0009_merge_route_and_tombstone_history.py",
    "Tests/backend/test_bridge.py",
}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True).strip()


def check(ref):
    upstream = git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}")
    git("merge-base", "--is-ancestor", upstream, "HEAD")
    paths = ["backend", "Tests/backend", "HealthSync", "HealthSync.xcodeproj",
             "Tests/HealthSyncTests", "Tests/HealthSyncUITests", "cloudflare"]
    changes = git("diff", "--no-renames", "--name-status", upstream, "--", *paths)
    problems = git("ls-files", "--others", "--exclude-standard", "--", *paths).splitlines()
    for entry in changes.splitlines():
        status, name = entry.split("\t", 1)
        if status == "M" and name in PATCHES:
            print("Review patch:", name)
        elif status != "A" or name not in ADDITIONS:
            problems.append(entry)
    if problems:
        raise SystemExit("Unexpected upstream differences\n" + "\n".join(problems))
    print("Official core matches", upstream)


if __name__ == "__main__":
    check(sys.argv[1])
