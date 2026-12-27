#!/usr/bin/env bash
# How long this checkout's iyi compiles against the published iyi 0.22.0: three programs, plain and --release, from nothing,
# after a comment, after a line of code and with nothing changed, ten runs a side in alternating order.
#
#     make iyi && bash bench/compile_speed_exercise.sh
#
# The new side is .build/iyi, which iyi built from this source (COMPILE_SPEED_NEW names another); the old one is the release
# seed.lock names. bench/compile_speed.ceiling holds no ratio yet: what is measured is printed and judged by nothing. On a
# quiet machine COMPILE_SPEED_RECORD=1 writes the CPU ratios there or lowers them, and from then on a run is red above them;
# COMPILE_SPEED_MUTATION=1, two seconds of work before each new build, has to be red then. COMPILE_SPEED_TARGET=1 asks for
# CPU ratios below 1. COMPILE_SPEED_RUNS=1 is a quick look.
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$(pwd -P)
. "$REPO/bench/lib/host.sh"
require_test_host
if [ "$HOST_OS" = windows ]; then
  host_limited 'the CPU time of a compiler and its children is read with wait4'
  exit 0
fi
[ -n "$PY" ] || { echo 'FAIL: Python is required' >&2; exit 1; }
NEW=${COMPILE_SPEED_NEW:-$REPO/.build/iyi}
[ -x "$NEW" ] || { echo "FAIL: no $NEW: make iyi builds it" >&2; exit 1; }
if "$NEW" version | grep -q 'not built in release mode'; then
  echo "FAIL: $NEW is not an optimised build: make iyi builds one" >&2
  exit 1
fi
OLD=$(sh "$REPO/scripts/seed.sh")
WORK=$(mktemp -d "${TMPDIR:-/tmp}/compile-speed.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
export LC_ALL=C
unset IYI_OPTS IYI_NATIVE_REGALLOC
HELPER="$REPO/bench/lib/native_speed.py"
CEILING="$REPO/bench/compile_speed.ceiling"
recorded() { grep -Ev '^(#|noise |$)' "$CEILING" >/dev/null; }

if [ "${COMPILE_SPEED_MUTATION:-0}" = 1 ]; then
  [ "${COMPILE_SPEED_RECORD:-0}" != 1 ] || { echo 'FAIL: cannot record a mutation' >&2; exit 1; }
  recorded || { echo 'FAIL: no ceiling is recorded that a slower compiler could break' >&2; exit 1; }
  cat > "$WORK/slower" <<EOF
#!/usr/bin/env python3
import os, sys, time
end = time.process_time() + 2
while time.process_time() < end:
    pass
os.execv('$NEW', ['$NEW'] + sys.argv[1:])
EOF
  chmod +x "$WORK/slower"
  NEW="$WORK/slower"
fi

"$PY" "$HELPER" compile-speed --old "$OLD" --new "$NEW" \
  --old-path "$(dirname "$OLD")/../share/iyi/src" --new-path "$REPO/src" \
  --sources "$REPO/samples/iyi/hello.iyi" "$REPO/samples/iyi/std_text.iyi" "$REPO/bench/fixtures/pipeline_declared_chain.iyi" \
  --runs "${COMPILE_SPEED_RUNS:-10}" --timeout "${COMPILE_SPEED_TIMEOUT:-1800}" \
  --directory "$WORK/runs" --out "$WORK/measurements.json"
LOGDIR=${SELFHOST_GATE_LOGS:-"$WORK"}
mkdir -p "$LOGDIR"
[ "$LOGDIR" = "$WORK" ] || cp "$WORK/measurements.json" "$LOGDIR/compile_speed.json"

if [ "${COMPILE_SPEED_RECORD:-0}" = 1 ]; then
  "$PY" "$HELPER" lower --allow-time-rows --metric cpu --ceiling "$CEILING" --measurements "$WORK/measurements.json" --write "$WORK/ceiling"
  cp "$WORK/ceiling" "$CEILING"
fi
# With one ceiling recorded every case needs its own, and not a silent NO CEILING.
if recorded; then
  "$PY" - "$CEILING" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, str(Path('bench/lib').resolve()))
from native_speed import parse_ceiling
_, ceilings = parse_ceiling(Path(sys.argv[1]).read_text())
expected = {(w, tier + '_' + case, 'cpu')
            for w in ('hello', 'std_text', 'pipeline_declared_chain')
            for tier in ('default', 'release')
            for case in ('cold', 'comment_edit', 'code_edit', 'unchanged')}
if set(ceilings) != expected:
    raise SystemExit('FAIL: missing or unexpected compile speed ceilings: ' + repr(expected ^ set(ceilings)))
PY
fi
"$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$WORK/measurements.json" --scale 1 --informational-metric wall --tsv "$LOGDIR/compile_speed.tsv"
if [ "${COMPILE_SPEED_TARGET:-0}" = 1 ]; then
  awk -F '\t' 'NR > 1 && $3 == "cpu" && $6 >= 1 { bad=1; print "FAIL: target ratio " $1 " " $2 " " $3 " " $6 > "/dev/stderr" } END { exit bad }' "$LOGDIR/compile_speed.tsv"
fi
