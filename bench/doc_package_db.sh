#!/usr/bin/env bash
# Print a comparable hash of the same package's doc JSON on each host.
# The package gate remains offline; this separate probe fetches one pinned tag.
set -eu

REPO="$(cd "$(dirname "$0")/.." && pwd)"
IYI="${IYI:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN* | Windows_NT)
    WORK="$(cygpath -m "$WORK")"
    PYTHON=python
    ;;
  *) PYTHON=python3 ;;
esac
trap 'rm -rf -- "$WORK"' EXIT

# Force the same checkout bytes even if the machine's git converts line endings.
# A hosted runner can lose its route to GitHub for minutes; git then waits out
# a 300 second connect timeout and the job dies before it reaches the compiler
# (job 155540166985 on Windows). Git has no connect-timeout setting, so where
# `timeout` exists each attempt is ended after 90 seconds, a transfer that
# slows below 1000 bytes a second for 30 is dropped, and the clone is tried
# three times: only a lasting outage fails the probe.
LIMIT=""
if timeout 5 true >/dev/null 2>&1; then LIMIT="timeout 90"; fi
attempt=1
while ! GIT_HTTP_LOW_SPEED_LIMIT=1000 GIT_HTTP_LOW_SPEED_TIME=30 \
  $LIMIT git -c core.autocrlf=false -c core.eol=lf -c advice.detachedHead=false \
    clone --quiet --depth 1 --branch v0.5.0 https://github.com/iyilang/db.git "$WORK/db"; do
  if [ "$attempt" -ge 3 ]; then
    echo "could not clone iyilang/db v0.5.0 in $attempt attempts" >&2
    exit 1
  fi
  attempt=$((attempt + 1))
  rm -rf -- "$WORK/db"
  sleep $((attempt * 5))
done
commit="$(git -C "$WORK/db" rev-parse HEAD)"
if [ "$commit" != 7eb102404dd9b005856b328d8cfba71a9009b19c ]; then
  echo "db v0.5.0 resolved to $commit, not the pinned commit" >&2
  exit 1
fi
"$IYI" doc --json "$WORK/db" > "$WORK/db-doc.json"
"$IYI" doc --json "$WORK/db" > "$WORK/db-doc-again.json"
"$PYTHON" - "$WORK/db-doc.json" "$WORK/db-doc-again.json" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

raw = Path(sys.argv[1]).read_bytes()
assert raw == Path(sys.argv[2]).read_bytes(), "db output changed between runs"
assert raw.endswith(b"\n") and b"\r" not in raw, "db JSON must use LF"
data = json.loads(raw)
assert set(data) == {"package", "kind", "compiler", "modules"}
assert data["kind"] == "package"
assert data["package"] == "github.com/iyilang/db"
assert [item["module"] for item in data["modules"]] == [
    "db", "db/core", "db/errors", "db/pooling", "db/query_params",
    "db/serializable", "db/spec", "db/testing/dummy_driver", "db/value",
]

def doc_count(value):
    if isinstance(value, dict):
        return int(bool(value.get("doc"))) + sum(doc_count(v) for v in value.values())
    if isinstance(value, list):
        return sum(doc_count(v) for v in value)
    return 0

for item in data["modules"]:
    assert set(item) == {"module", "api"}
    assert item["api"]["module"] == item["module"]
    assert doc_count(item["api"]), "no doc comments in " + item["module"]
print("db v0.5.0 doc JSON compiler:", data["compiler"])
print("db v0.5.0 doc JSON sha256:", hashlib.sha256(raw).hexdigest())
PY
