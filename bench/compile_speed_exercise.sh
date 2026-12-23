#!/usr/bin/env bash
# Compare the self-built command driver with the published 0.22.0 compiler.
# COMPILE_SPEED_RECORD=1 records or lowers CPU ceilings; COMPILE_SPEED_TARGET=1 also requires CPU ratios below 1.
# COMPILE_SPEED_MUTATION=1 inserts CPU work before each self-hosted invocation and must fail the recorded gate.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$(pwd -P)
. "$REPO/bench/lib/host.sh"
require_test_host
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited 'compile speed compares the published darwin arm64 compiler on macOS arm64'
  exit 0
fi
[ -n "$PY" ] || { echo 'FAIL: Python is required' >&2; exit 1; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/compile-speed.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export IYI_PATH="$REPO/src" IYI_CACHE_DIR="$WORK/bootstrap-cache" LC_ALL=C
unset IYI_OPTS IYI_NATIVE_REGALLOC
ARCHIVE="$WORK/iyi-0.22.0-darwin-arm64.tar.gz"
curl -fsSL 'https://github.com/iyilang/iyi/releases/download/v0.22.0/iyi-0.22.0-darwin-arm64.tar.gz' -o "$ARCHIVE"
echo "e5bf385f86ad4eddf4515f3f55c3715ba71b47c08b7428f1c236dcb991e383de  $ARCHIVE" | shasum -a 256 -c -
mkdir "$WORK/release"
tar -xzf "$ARCHIVE" -C "$WORK/release"
# Build the compiler from the checkout, then use it to build the command driver.
"$REPO/bin/iyi" build "$REPO/src/compiler/tools/compile_native.iyi" -o "$WORK/bootstrap" --release
"$WORK/bootstrap" "$REPO/src/compiler/tools/compile_native.iyi" -o "$WORK/self-tool" --pipeline typed --prelude --release
"$WORK/self-tool" "$REPO/src/compiler/stage1.iyi" -o "$WORK/self" --pipeline typed --prelude --release
if [ "${COMPILE_SPEED_MUTATION:-0}" = 1 ]; then
  mv "$WORK/self" "$WORK/self-real"
  cat > "$WORK/self" <<EOF
#!/usr/bin/env python3
import os, time
end = time.process_time() + 2
while time.process_time() < end:
    pass
os.execv('$WORK/self-real', ['$WORK/self-real'] + __import__('sys').argv[1:])
EOF
  chmod +x "$WORK/self"
fi
HELPER="$REPO/bench/lib/native_speed.py"
CEILING="$REPO/bench/compile_speed.ceiling"
"$PY" "$HELPER" compile-speed --old "$WORK/release/bin/iyi" --new "$WORK/self" \
  --old-path "$WORK/release/share/iyi/src" --new-path "$REPO/src" \
  --sources "$REPO/samples/iyi/hello.iyi" "$REPO/samples/iyi/std_text.iyi" "$REPO/bench/fixtures/pipeline_declared_chain.iyi" \
  --self-source "$REPO/src/compiler/stage1.iyi" \
  --runs "${COMPILE_SPEED_RUNS:-10}" --timeout "${COMPILE_SPEED_TIMEOUT:-1800}" \
  --directory "$WORK/runs" --out "$WORK/measurements.json"
LOGDIR=${SELFHOST_GATE_LOGS:-"$WORK"}
mkdir -p "$LOGDIR"
cp "$WORK/measurements.json" "$LOGDIR/compile_speed.json"
"$PY" - "$WORK/measurements.json" <<'PY'
import json
import sys

for row in json.load(open(sys.argv[1], encoding="utf-8"))["rows"]:
    if row["metric"] != "cpu":
        continue
    counts = {arm: [sample["instructions"] for sample in row[arm]] for arm in ("hosted", "native")}
    if all(all(value > 0 for value in values) for values in counts.values()):
        print("%s %s instructions hosted=%s native=%s" %
              (row["workload"], row["mode"], min(counts["hosted"]), min(counts["native"])))
    else:
        print("%s %s instructions unavailable" % (row["workload"], row["mode"]))
PY
if [ "${COMPILE_SPEED_RECORD:-0}" = 1 ]; then
  [ "${COMPILE_SPEED_MUTATION:-0}" != 1 ] || { echo 'FAIL: cannot record a mutation' >&2; exit 1; }
  "$PY" "$HELPER" lower --allow-time-rows --metric cpu --ceiling "$CEILING" --measurements "$WORK/measurements.json" --write "$WORK/ceiling"
  cp "$WORK/ceiling" "$CEILING"
fi
# Require every case to have a recorded CPU ceiling, not a silent NO CEILING.
"$PY" - "$CEILING" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, str(Path('bench/lib').resolve()))
from native_speed import parse_ceiling
_, ceilings = parse_ceiling(Path(sys.argv[1]).read_text())
expected = {(w, tier + '_' + case, metric)
            for w in ('hello', 'std_text', 'pipeline_declared_chain')
            for tier in ('default', 'release')
            for case in ('cold', 'comment_edit', 'code_edit', 'unchanged')
            for metric in ('cpu',)}
expected.add(('self_compile', 'release_cold', 'cpu'))
if set(ceilings) != expected:
    raise SystemExit('FAIL: missing or unexpected compile speed ceilings: ' + repr(expected ^ set(ceilings)))
PY
"$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$WORK/measurements.json" --scale 1 --informational-metric wall --tsv "$LOGDIR/compile_speed.tsv"
if [ "${COMPILE_SPEED_TARGET:-0}" = 1 ]; then
  awk -F '\t' 'NR > 1 && $3 == "cpu" && $6 >= 1 { bad=1; print "FAIL: target ratio " $1 " " $2 " " $3 " " $6 > "/dev/stderr" } END { exit bad }' "$LOGDIR/compile_speed.tsv"
fi
