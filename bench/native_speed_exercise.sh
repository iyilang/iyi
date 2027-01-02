#!/usr/bin/env bash
# native_speed: how fast programs built by the native back end run, against the hosted LLVM compiler's builds of the
# same programs, in the matched mode.
#
#   default   a build with no -O flag on both sides: LLVM -O0 against the native default optimizer tier
#   release   --release on both sides: LLVM -O3 against the release tier
#
# Each bench/fixtures/native_speed/workloads/*.iyi program is built four ways and timed in interleaved rounds under
# `/usr/bin/time -l`. A row is workload, mode and metric; its ratio is native over hosted, each side's least run.
# Cycles, CPU time and instructions are measured and printed for every pair, and written to the logs.
#
# What is judged is the rows bench/native_speed.ceiling holds, and it holds instruction rows: an instruction ratio is
# the same on another machine and under another load, and a cycle or CPU-time ratio is not (two runs here, minutes
# apart on a busy machine, put one pair's cycle ratio at 4.85 and at 3.42). A ceiling may only fall. A row fails when
# its ratio is over its ceiling by more than the metric's noise term or its runs spread too far to judge (for an
# instruction row, either side's counts by more than two percent, whatever the noise term); a pair fails
# when its two sides print different `result=` lines or when --release built the default executable. A row the file
# does not hold is reported and judged by nothing.
#
# It builds and runs darwin arm64 executables under `/usr/bin/time -l`, so it measures on macOS arm64 only; every
# other host reports itself host-limited and exits 0. A macOS host that reports no cycle counts (a virtual machine)
# builds and runs everything and compares the results, and its ratios are printed and not judged.
#
#   NATIVE_SPEED_RUNS             interleaved runtime rounds (default 5)
#   NATIVE_SPEED_TOLERANCE_SCALE  the multiplier on a noise term (default 1, on every kind of run)
#   NATIVE_SPEED_LOWER=1          lowers measured ceilings, and adds an instruction row for a pair whose counts repeat
#                                 within half a percent over five runs; in CI the proposal is written to the logs
#   NATIVE_SPEED_LATENCY=1        also measures the compiler: the tool built at the release tier against the tool the
#                                 hosted compiler builds with --release, each compiling the compiler at --release
#                                 (rows `latency selfbuild wall|cpu|footprint`). It needs the memory of that build.
#   NATIVE_SPEED_LATENCY_TIMEOUT  the per-compile timeout of that arm, in seconds (default 1800)
#   NATIVE_SPEED_TARGET=1         holds cycles, every row the file holds and the latency rows to 1.00 instead of a
#                                 ceiling: the native build is no slower than LLVM's. It is asked for by hand and
#                                 nothing arms it: it judges cycles, which do not repeat from run to run.
#
#   bash bench/native_speed_exercise.sh
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited 'native_speed: the measurements build and run darwin arm64 executables; they are taken on macOS arm64 only'
  exit 0
fi
[ -n "$PY" ] || { echo "FAIL: a working Python interpreter is required" >&2; exit 1; }
. "$REPO/bench/lib/mutation.sh" || exit 1
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_OPTS IYI_NATIVE_REGALLOC
export LC_ALL=C

WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-speed.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
export IYI_CACHE_DIR="$(native_path "$WORK/cache")"
trap 'exit 130' INT
trap 'exit 143' TERM
LOGDIR=${SELFHOST_GATE_LOGS:-"$WORK"}
mkdir -p "$LOGDIR" || exit 1
HELPER="$REPO/bench/lib/native_speed.py"
FIX="$REPO/bench/fixtures/native_speed"
CEILING="$REPO/bench/native_speed.ceiling"
IYI="$REPO/bench/lib/hosted"
STAGE1="$WORK/iyi-stage1"
SOURCE="$REPO/src/compiler/stage1.iyi"
TOOL_SOURCE="$REPO/src/compiler/tools/compile_native.iyi"
RUNS=${NATIVE_SPEED_RUNS:-5}
SCALE=${NATIVE_SPEED_TOLERANCE_SCALE:-1}
failed=0
fail() { echo "FAIL: $*"; failed=1; }

case "$RUNS" in
  ''|*[!0-9]*) fail "NATIVE_SPEED_RUNS must be a positive integer"; RUNS=5 ;;
  *)
    RUNS="${RUNS#"${RUNS%%[!0]*}"}"
    if [ -z "$RUNS" ]; then fail "NATIVE_SPEED_RUNS must be a positive integer"; RUNS=5; fi
    ;;
esac
# Glob discovery must not silently retire a workload named by the ceiling.
check_ceiling_workloads() {
  local ceiling="$1" directory="$2" names="$WORK/ceiling-workloads.list" name missing=0
  if ! awk 'NF == 4 && $1 !~ /^#/ && $1 != "noise" && $1 != "latency" && !seen[$1]++ { print $1 }' \
    "$ceiling" >"$names"; then
    fail "cannot read speed ceiling $ceiling"
    return 1
  fi
  while IFS= read -r name; do
    if [ ! -f "$directory/$name.iyi" ]; then
      fail "speed ceiling workload $name has no source"
      missing=1
    fi
  done <"$names"
  return "$missing"
}


# Fixture checks return 1 only for a wrong verdict; setup failures return 2.
check_judge_fixtures() {
  local fixture rc
  for fixture in "$FIX"/judge/pass_*.json "$FIX"/judge/fail_*.json; do
    [ -f "$fixture" ] || return 2
    rc=0
    "$PY" "$(native_path "$HELPER")" judge --fixture "$(native_path "$fixture")" >"$WORK/fixture.log" 2>&1 || rc=$?
    if [ "$rc" -eq 1 ]; then cat "$WORK/fixture.log"; return 1; fi
    if [ "$rc" -ne 0 ]; then cat "$WORK/fixture.log"; return 2; fi
  done
  return 0
}

# Keep this fixture in WORK: it must prove an instruction failure even when
# the primary cycles row passes, and the mutation below removes that row.
check_instruction_judge() {
  local fixture="$WORK/instructions-fixture.json" rc=0
  cat >"$fixture" <<'JSON'
{"ceiling":"noise cycles 0.05\nnoise instructions 0.02\nprobe default cycles 1.20\nprobe default instructions 1.10\n",
 "measurements":{"rows":[{"workload":"probe","mode":"default",
   "hosted":[{"cycles":100,"instructions":100,"footprint":1048576,"result":"42"}],
   "native":[{"cycles":100,"instructions":120,"footprint":1048576,"result":"42"}]}]},
 "scale":1,"target":false,"expect":"FAIL"}
JSON
  "$PY" "$(native_path "$HELPER")" judge --fixture "$(native_path "$fixture")" >"$WORK/instructions-fixture.log" 2>&1 || rc=$?
  if [ "$rc" -eq 1 ]; then cat "$WORK/instructions-fixture.log"; return 1; fi
  if [ "$rc" -ne 0 ]; then cat "$WORK/instructions-fixture.log"; return 2; fi
  return 0
}
# What the writer may write. A new row is an instruction row whose counts repeat (stable); counts that wobble by a
# percent seed nothing (wobbly); no time row is ever added. An existing row is not lowered from five runs that
# spread, though a stable median follows after a retry (unstable), nor from fewer than five runs (short).
check_instruction_writer() {
  "$PY" - "$WORK" <<'PY' || return 2
import json, pathlib, sys
work = pathlib.Path(sys.argv[1])
def sample(instructions):
    return {"cycles": 100, "cpu": 1, "instructions": instructions,
            "footprint": 1048576, "result": "42"}
def row(name, hosted, native):
    return {"workload": name, "mode": "default",
            "hosted": [sample(x) for x in hosted], "native": [sample(x) for x in native]}
rows = [
    row("stable", [100]*5, [120]*5),
    row("wobbly", [100]*5, [100, 101, 101, 101, 101]),
    row("unstable", [100]*10, [100, 103, 103, 103, 103, 100, 100, 100, 100, 100]),
    row("short", [100]*3, [50]*3),
]
(work / "instructions-writer.json").write_text(json.dumps({"rows": rows}), encoding="utf-8")
(work / "instructions-writer.ceiling").write_text(
    "noise cycles 0.05\nnoise cpu 0.10\nnoise instructions 0.02\n"
    "unstable default instructions 1.50\nshort default instructions 1.50\n",
    encoding="utf-8")
PY
  "$PY" "$(native_path "$HELPER")" lower --ceiling "$(native_path "$WORK/instructions-writer.ceiling")" \
    --measurements "$(native_path "$WORK/instructions-writer.json")" \
    --write "$(native_path "$WORK/instructions-writer.out")" >"$WORK/instructions-writer.log" 2>&1 || return 2
  if ! grep -Fxq 'stable default instructions 1.20' "$WORK/instructions-writer.out" ||
     grep -Eq '^wobbly default ' "$WORK/instructions-writer.out" ||
     ! grep -Fxq 'unstable default instructions 1.50' "$WORK/instructions-writer.out" ||
     ! grep -Fxq 'short default instructions 1.50' "$WORK/instructions-writer.out" ||
     grep -Eq '^[a-z]+ default (cycles|cpu) ' "$WORK/instructions-writer.out"; then
    echo 'decisive: the writer added a row it must not add, or lowered one it must not lower'
    cat "$WORK/instructions-writer.out"
    return 1
  fi
  return 0
}
# A row the ceiling file does not hold is reported and fails nothing; the row beside it that the file holds is judged.
check_missing_row() {
  "$PY" - "$WORK" <<'PY' || return 2
import json, pathlib, sys
work = pathlib.Path(sys.argv[1])
sample = {"cycles": 100, "cpu": 1, "instructions": 100, "footprint": 1048576, "result": "42"}
rows = [{"workload": name, "mode": "default", "hosted": [sample], "native": [sample]} for name in ("held", "other")]
(work / "missing-row.json").write_text(json.dumps({"rows": rows}), encoding="utf-8")
(work / "missing-row.ceiling").write_text(
    "noise cycles 0.05\nnoise cpu 0.10\nnoise instructions 0.02\nheld default instructions 1.00\n", encoding="utf-8")
PY
  local rc=0
  "$PY" "$(native_path "$HELPER")" judge --ceiling "$(native_path "$WORK/missing-row.ceiling")" \
    --measurements "$(native_path "$WORK/missing-row.json")" --scale 1 >"$WORK/missing-row.log" 2>&1 || rc=$?
  if [ "$rc" -eq 1 ]; then
    echo 'decisive: a row without a ceiling failed the run'
    cat "$WORK/missing-row.log"
    return 1
  fi
  if [ "$rc" -ne 0 ] || ! grep -Eq '^  held default instructions .* PASS$' "$WORK/missing-row.log" ||
     ! grep -Eq '^  other default instructions .* NO CEILING$' "$WORK/missing-row.log"; then
    cat "$WORK/missing-row.log"
    return 2
  fi
  return 0
}




check_writer() {
  local fixture="$FIX/judge/writer_raise.json"
  "$PY" - "$(native_path "$fixture")" "$(native_path "$WORK/writer.ceiling")" <<'PY' || return 2
import json, pathlib, sys
fixture = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
pathlib.Path(sys.argv[2]).write_text(fixture["ceiling"], encoding="utf-8")
PY
  "$PY" "$(native_path "$HELPER")" lower --ceiling "$(native_path "$WORK/writer.ceiling")" \
    --measurements "$(native_path "$fixture")" --write "$(native_path "$WORK/writer.out")" || return 2
  "$PY" - "$(native_path "$fixture")" "$(native_path "$WORK/writer.out")" <<'PY'
import json, pathlib, sys
fixture = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
lines = [line.split() for line in pathlib.Path(sys.argv[2]).read_text(encoding="utf-8").splitlines()]
rows = [row for row in lines if row[:3] == ["arith", "default", "cycles"]]
if len(rows) != 1 or len(rows[0]) != 4:
    sys.exit(2)
if rows[0][3] != fixture["expect"]:
    print("decisive: the writer changed the 1.20 ceiling to " + rows[0][3])
    sys.exit(1)
PY
}

build() {
  local compiler="$1" src="$2" output="$3" log="$4"
  shift 4
  mkdir -p "$(dirname "$output")" || return 1
  "$compiler" build "$@" -o "$(native_path "$output")" "$(native_path "$src")" >"$log" 2>&1
}

merge_measurements() {
  "$PY" - "$@" <<'PY'
import json, pathlib, sys
out, *inputs = sys.argv[1:]
rows = []
for name in inputs:
    rows.extend(json.loads(pathlib.Path(name).read_text(encoding="utf-8"))["rows"])
pathlib.Path(out).write_text(json.dumps({"rows": rows}, indent=2) + "\n", encoding="utf-8")
PY
}

# A mutation is decisive only when a measured ratio crosses its ceiling, not
# when a build, a result comparison or the noise check fails.
check_pinned_allocator() {
  local mut="$WORK/pin" name rc
  [ -f "$WORK/runtime.json" ] || return 2
  mkdir -p "$mut"
  "$PY" - "$WORK/runtime.json" "$mut/baseline.json" <<'PY' || return 2
import json, pathlib, sys
data = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
rows = [row for row in data["rows"] if row["mode"] == "default" and row["workload"] in ("arith", "fannkuch")]
if len(rows) != 2:
    sys.exit(2)
pathlib.Path(sys.argv[2]).write_text(json.dumps({"rows": rows}), encoding="utf-8")
PY
  if ! NATIVE_SPEED_LOWER=0 "$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$mut/baseline.json" --scale 1 >"$mut/baseline.log" 2>&1; then
    cat "$mut/baseline.log"
    return 2
  fi
  if ! build "$IYI" "$SOURCE" "$mut/iyi-stage1" "$mut/stage1.log" --release; then cat "$mut/stage1.log"; return 2; fi
  : >"$mut/pairs.tsv"
  for name in arith fannkuch; do
    if ! build "$mut/iyi-stage1" "$FIX/workloads/$name.iyi" "$mut/$name/a.out" "$mut/$name.log"; then cat "$mut/$name.log"; return 2; fi
    printf '%s\tdefault\t%s\t%s\n' "$name" "$WORK/hosted-default/$name/a.out" "$mut/$name/a.out" >>"$mut/pairs.tsv"
  done
  "$PY" "$HELPER" measure --pairs "$mut/pairs.tsv" --runs 3 --timeout 300 --out "$mut/measure.json" || return 2
  rc=0
  NATIVE_SPEED_LOWER=0 "$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$mut/measure.json" \
    --scale 1 --tsv "$mut/report.tsv" >"$mut/judge.log" 2>&1 || rc=$?
  cat "$mut/judge.log"
  [ "$rc" -eq 0 ] && return 0
  [ "$rc" -eq 1 ] || return 2
  if awk -F '\t' 'NR > 1 { if ($12 == "FAIL") bad++; else if ($12 != "PASS" && $12 != "NO CEILING") invalid++ } END { exit !(bad > 0 && invalid == 0) }' "$mut/report.tsv"; then
    echo "decisive: the pinned allocator exceeded a committed ceiling"
    return 1
  fi
  return 2
}

check_wrong_code() {
  local mut="$WORK/wrong-code"
  [ -x "$WORK/hosted-default/arith/a.out" ] || return 2
  mkdir -p "$mut"
  if ! build "$IYI" "$SOURCE" "$mut/iyi-stage1" "$mut/stage1.log" --release; then cat "$mut/stage1.log"; return 2; fi
  if ! build "$mut/iyi-stage1" "$FIX/workloads/arith.iyi" "$mut/arith/a.out" "$mut/arith.log"; then cat "$mut/arith.log"; return 2; fi
  "$PY" - "$WORK/hosted-default/arith/a.out" "$mut/arith/a.out" <<'PY'
import re, subprocess, sys
try:
    hosted = subprocess.run([sys.argv[1]], capture_output=True, text=True, timeout=300)
    if hosted.returncode != 0:
        sys.exit(2)
    expected = re.findall(r"(?m)^result=(.*)$", hosted.stdout)
    if len(expected) != 1:
        sys.exit(2)
    try:
        native = subprocess.run([sys.argv[2]], capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        print("decisive: mutated program timed out")
        sys.exit(1)
    actual = re.findall(r"(?m)^result=(.*)$", native.stdout)
    if native.returncode != 0 or actual != expected:
        print("decisive: mutated program failed or produced a different result")
        sys.exit(1)
except (OSError, subprocess.TimeoutExpired):
    sys.exit(2)
PY
}

# Whether every run in a measurement file carries a cycle count. A virtual machine reports none.
has_cycle_counts() {
  "$PY" - "$(native_path "$1")" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as src:
    rows = json.load(src)["rows"]
counted = all(sample.get("cycles", 0) > 0 for row in rows for arm in ("hosted", "native") for sample in row[arm])
sys.exit(0 if counted else 1)
PY
}

# Without cycle counts a host judges results only: a ratio over its ceiling passes there, and a result mismatch
# still fails. Such a host (a virtual machine) counts no instructions either, and the ceiling file holds instruction
# rows: a row held in a metric the host did not count is left out there, not refused as an invalid measurement.
# Checked twice: on a ceiling written here that holds a cycle, a CPU and an instruction row, and on the committed
# file with a run of every pair it names, so a row of a new kind there cannot break that host unseen.
check_results_only() {
  "$PY" - "$(native_path "$WORK")" "$(native_path "$CEILING")" <<'PY' || return 2
import json, pathlib, sys
work, committed = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
def sample(cpu, result):
    return {"cycles": 0, "cpu": cpu, "instructions": 0, "footprint": 1048576, "result": result}
def rows(pairs, native_result, native_cpu):
    # Every pair runs native_cpu times as long as its hosted twin, and the first pair prints native_result.
    return {"rows": [{"workload": workload, "mode": mode, "hosted": [sample(1.0, "42")],
                      "native": [sample(native_cpu, native_result if (workload, mode) == pairs[0] else "42")]}
                     for workload, mode in pairs]}
held = sorted({tuple(line.split()[:2]) for line in committed.read_text(encoding="utf-8").splitlines()
               if len(line.split()) == 4 and not line.startswith(("#", "noise"))})
if not held:
    sys.exit("the committed ceiling names no pair")
(work / "results-only.ceiling").write_text(
    "noise cycles 0.05\nnoise cpu 0.10\nnoise instructions 0.05\n"
    "probe default cycles 1.00\nprobe default cpu 1.00\nprobe default instructions 1.00\n", encoding="utf-8")
for name, pairs in (("written", [("probe", "default")]), ("committed", held)):
    (work / ("results-only-%s-slow.json" % name)).write_text(json.dumps(rows(pairs, "42", 9.0)), encoding="utf-8")
    (work / ("results-only-%s-wrong.json" % name)).write_text(json.dumps(rows(pairs, "43", 1.0)), encoding="utf-8")
PY
  local name ceiling rc
  for name in written committed; do
    ceiling="$WORK/results-only.ceiling"
    [ "$name" = committed ] && ceiling="$CEILING"
    rc=0
    "$PY" "$(native_path "$HELPER")" judge --ceiling "$(native_path "$ceiling")" \
      --measurements "$(native_path "$WORK/results-only-$name-slow.json")" --scale 1 --results-only >"$WORK/results-only-slow.log" 2>&1 || rc=$?
    if [ "$rc" -ne 0 ] || ! grep -Fq 'NOT JUDGED' "$WORK/results-only-slow.log"; then
      if grep -Fq 'native speed: invalid ' "$WORK/results-only-slow.log"; then
        echo "decisive: on a host with no counts, a row the $name ceiling holds in a metric that host did not count was refused as an invalid measurement"
        cat "$WORK/results-only-slow.log"
        return 1
      fi
      echo "the $name ceiling, on a host with no counts: a slow pair with the same results exited $rc"
      cat "$WORK/results-only-slow.log"; return 2
    fi
    rc=0
    "$PY" "$(native_path "$HELPER")" judge --ceiling "$(native_path "$ceiling")" \
      --measurements "$(native_path "$WORK/results-only-$name-wrong.json")" --scale 1 --results-only >"$WORK/results-only-wrong.log" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ]; then
      echo 'decisive: a result mismatch passed on a host without cycle counts'
      cat "$WORK/results-only-wrong.log"
      return 1
    fi
    # The run must fail for the result: an error exit is not that verdict.
    if [ "$rc" -ne 1 ] || ! grep -Eq ' RESULT$' "$WORK/results-only-wrong.log"; then cat "$WORK/results-only-wrong.log"; return 2; fi
  done
  return 0
}

echo "== 1. judge fixtures and ceiling writer"
fixture_rc=0
check_judge_fixtures || fixture_rc=$?
if [ "$fixture_rc" -ne 0 ]; then fail "judge fixtures failed (exit $fixture_rc)"; fi
writer_rc=0
check_writer || writer_rc=$?
if [ "$writer_rc" -ne 0 ]; then fail "ceiling writer failed (exit $writer_rc)"; fi
instruction_rc=0
check_instruction_judge || instruction_rc=$?
if [ "$instruction_rc" -ne 0 ]; then fail "instruction judge fixture failed (exit $instruction_rc)"; fi
instruction_writer_rc=0
check_instruction_writer || instruction_writer_rc=$?
if [ "$instruction_writer_rc" -ne 0 ]; then fail "instruction writer fixture failed (exit $instruction_writer_rc)"; fi
missing_row_rc=0
check_missing_row || missing_row_rc=$?
if [ "$missing_row_rc" -ne 0 ]; then fail "missing-row fixture failed (exit $missing_row_rc)"; fi
results_only_rc=0
check_results_only || results_only_rc=$?
if [ "$results_only_rc" -ne 0 ]; then fail "results-only fixture failed (exit $results_only_rc)"; fi
if [ "$fixture_rc" -eq 0 ] && [ "$writer_rc" -eq 0 ] && [ "$instruction_rc" -eq 0 ] && [ "$instruction_writer_rc" -eq 0 ] &&
   [ "$missing_row_rc" -eq 0 ] && [ "$results_only_rc" -eq 0 ]; then
  echo "  judge and writer fixtures passed"
fi
echo "== 1b. ceiling workload inventory"
mkdir -p "$WORK/inventory" || { fail "cannot create inventory fixture"; exit 1; }
: >"$WORK/inventory/w0_present.iyi"
printf '# inventory fixture\nnoise cycles 0.05\nw0_present default cycles 1.00\nw0_missing release cpu 1.00\nlatency selfbuild wall 1.00\n' >"$WORK/inventory.ceiling"
inventory_rc=0
( check_ceiling_workloads "$WORK/inventory.ceiling" "$WORK/inventory" ) >"$WORK/inventory.log" 2>&1 || inventory_rc=$?
if [ "$inventory_rc" -ne 1 ] || [ "$(cat "$WORK/inventory.log")" != 'FAIL: speed ceiling workload w0_missing has no source' ]; then
  fail "ceiling workload inventory did not reject a missing source"
  cat "$WORK/inventory.log"
  echo "SOME NATIVE SPEED CHECKS FAILED"
  exit 1
fi
echo "  source-inventory proof: $(cat "$WORK/inventory.log")"
if ! check_ceiling_workloads "$CEILING" "$FIX/workloads"; then
  echo "SOME NATIVE SPEED CHECKS FAILED"
  exit 1
fi
echo "  all ceiling workload sources present"


echo "== 2. build the self-hosted compiler"
stage1_ok=0
if build "$IYI" "$SOURCE" "$STAGE1" "$WORK/stage1.log" --release; then
  stage1_ok=1
  echo "  built iyi-stage1 with hosted --release"
else
  fail "hosted compiler could not build iyi-stage1"
  tail -n 40 "$WORK/stage1.log"
fi

echo "== 3. build both modes and check that native --release changes code"
builds_ok=0
native_release=unknown
if [ "$stage1_ok" -eq 1 ]; then
  builds_ok=1
  : >"$WORK/pairs.tsv"
  for src in "$FIX"/workloads/*.iyi; do
    [ -f "$src" ] || { fail "no speed workloads found"; builds_ok=0; break; }
    name="$(basename "$src" .iyi)"
    hdefault="$WORK/hosted-default/$name/a.out"
    hrelease="$WORK/hosted-release/$name/a.out"
    ndefault="$WORK/native-default/$name/a.out"
    nrelease="$WORK/native-release/$name/a.out"
    if ! build "$IYI" "$src" "$hdefault" "$WORK/$name.hosted-default.log"; then
      fail "hosted default build failed for $name"; tail -n 20 "$WORK/$name.hosted-default.log"; builds_ok=0
    fi
    if ! build "$IYI" "$src" "$hrelease" "$WORK/$name.hosted-release.log" --release; then
      fail "hosted release build failed for $name"; tail -n 20 "$WORK/$name.hosted-release.log"; builds_ok=0
    fi
    if ! build "$STAGE1" "$src" "$ndefault" "$WORK/$name.native-default.log"; then
      fail "native default build failed for $name"; tail -n 20 "$WORK/$name.native-default.log"; builds_ok=0
    fi
    if build "$STAGE1" "$src" "$nrelease" "$WORK/$name.native-release.log" --release; then
      native_release=yes
      if [ -f "$ndefault" ] && cmp -s "$ndefault" "$nrelease"; then
        fail "--release changes nothing for $name"
      fi
    else
      fail "native release build failed for $name"; tail -n 20 "$WORK/$name.native-release.log"; builds_ok=0
      native_release=failed
    fi
    printf '%s\tdefault\t%s\t%s\n' "$name" "$hdefault" "$ndefault" >>"$WORK/pairs.tsv"
    printf '%s\trelease\t%s\t%s\n' "$name" "$hrelease" "$nrelease" >>"$WORK/pairs.tsv"
  done
fi

echo "== 4. runtime measurements"
runtime_ok=0
counters=0
if [ "$builds_ok" -eq 1 ] && [ "$failed" -eq 0 ]; then
  if "$PY" "$HELPER" measure --pairs "$WORK/pairs.tsv" --runs "$RUNS" --timeout 300 --out "$WORK/runtime.json"; then
    runtime_ok=1
    if has_cycle_counts "$WORK/runtime.json"; then
      counters=1
      "$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$WORK/runtime.json" --scale "$SCALE" \
        --tsv "$WORK/runtime.tsv" || fail "runtime verdicts failed"
      # A ceiling file that holds none of the measured rows would judge nothing.
      if [ "${NATIVE_SPEED_LOWER:-0}" != 1 ] &&
         ! awk -F '\t' 'NR > 1 && $3 == "instructions" && $12 == "PASS" { judged = 1 } END { exit !judged }' "$WORK/runtime.tsv"; then
        fail "no instruction row was judged: bench/native_speed.ceiling holds none of the measured rows"
      fi
    else
      host_limited "this host reports no cycle counts: the results are compared, and the ratios are printed and not judged"
      "$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$WORK/runtime.json" --scale "$SCALE" \
        --tsv "$WORK/runtime.tsv" --results-only || fail "a workload's two sides print different results, or --release changed nothing"
    fi
    cp "$WORK/runtime.tsv" "$LOGDIR/native_speed.tsv" || fail "could not write native_speed.tsv"
    cp "$WORK/runtime.json" "$LOGDIR/native_speed.json" || fail "could not write native_speed.json"
  else
    fail "runtime measurement failed"
  fi
fi

target=0
if [ "${NATIVE_SPEED_TARGET:-0}" = 1 ]; then target=1; fi

echo "== 5. compiler latency"
# The compiler measured is the tool, the root the fixed-point gate builds. Both sides are --release builds of it: the
# hosted compiler's (LLVM), and the one that tool builds from the same source at the release tier.
latency_ok=0
OLD_TOOL="$WORK/latency-hosted/iyi-compile-native"
NEW_TOOL="$WORK/latency-native/iyi-compile-native"
if [ "${NATIVE_SPEED_LATENCY:-0}" != 1 ] && [ "$target" -eq 0 ]; then
  echo "  not measured (NATIVE_SPEED_LATENCY=1 measures it)"
elif ! build "$IYI" "$TOOL_SOURCE" "$OLD_TOOL" "$WORK/latency-hosted.log" --release; then
  fail "the hosted compiler could not build the tool with --release"; tail -n 40 "$WORK/latency-hosted.log"
elif ! mkdir -p "$WORK/latency-native" ||
     ! "$OLD_TOOL" "$TOOL_SOURCE" -o "$NEW_TOOL" --pipeline typed --prelude --release >"$WORK/latency-native.log" 2>&1; then
  fail "the tool could not build itself at the release tier"; tail -n 40 "$WORK/latency-native.log"
elif "$PY" "$HELPER" latency --old "$OLD_TOOL" --new "$NEW_TOOL" --source "$TOOL_SOURCE" --runs 3 \
  --timeout "${NATIVE_SPEED_LATENCY_TIMEOUT:-1800}" --out "$WORK/latency.json"; then
  latency_ok=1
  "$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$WORK/latency.json" --scale "$SCALE" \
    --tsv "$WORK/latency.tsv" || fail "latency verdicts failed"
  if [ -f "$LOGDIR/native_speed.tsv" ]; then
    tail -n +2 "$WORK/latency.tsv" >>"$LOGDIR/native_speed.tsv" || fail "could not append latency rows"
  fi
else
  fail "latency measurement failed"
fi

echo "== 6. target check"
if [ "$target" -eq 0 ]; then
  echo "  native target not selected"
elif [ "$runtime_ok" -eq 1 ] && [ "$latency_ok" -eq 1 ]; then
  target_runs=$((RUNS * 2))
  if "$PY" "$HELPER" measure --pairs "$WORK/pairs.tsv" --runs "$target_runs" --timeout 300 --out "$WORK/target-runtime.json" \
    && "$PY" "$HELPER" latency --old "$OLD_TOOL" --new "$NEW_TOOL" --source "$TOOL_SOURCE" --runs "$target_runs" \
      --timeout "${NATIVE_SPEED_LATENCY_TIMEOUT:-1800}" --out "$WORK/target-latency.json" \
    && merge_measurements "$WORK/target.json" "$WORK/target-runtime.json" "$WORK/target-latency.json"; then
    "$PY" "$HELPER" judge --ceiling "$CEILING" --measurements "$WORK/target.json" --scale 1 --target || fail "target check failed"
  else
    fail "target check could not measure every runtime and latency row"
  fi
else
  fail "target check needs runtime and latency measurements"
fi

echo "== 7. mutation proofs"
if [ "$counters" -eq 1 ]; then
  prove_mutation "pinned allocator regresses runtime" "$REPO/src/compiler/native/regalloc.iyi" \
    $'  if choice.nil?\n    return true' $'  if choice.nil?\n    return false' -- check_pinned_allocator || fail "allocator mutation was not proven"
else
  host_limited "the allocator mutation proof is judged by ratios, which need cycle counts"
fi
prove_mutation "wrong signed comparison changes the result" "$REPO/src/compiler/native/aarch64/isel.iyi" \
  $'  elsif ordinal == 8_i64\n    return cond_lt' $'  elsif ordinal == 8_i64\n    return cond_le' -- check_wrong_code || fail "wrong-code mutation was not proven"
prove_mutation "a host without cycle counts still compares results" "$HELPER" \
  '                failure = verdict in ("RESULT", "COSMETIC")' \
  '                failure = False' -- check_results_only || fail "results-only mutation was not proven"
prove_mutation "a row held in a metric the host did not count is left out where results are compared" "$HELPER" \
  '        held = key in ceilings and (counted or not results_only)' \
  '        held = key in ceilings' -- check_results_only || fail "uncounted-row mutation was not proven"
prove_mutation "judge detects an exceeded ceiling" "$HELPER" 'if ratio > bound:' 'if False:' -- check_judge_fixtures || fail "judge mutation was not proven"
prove_mutation "judge detects an exceeded instruction ceiling" "$HELPER" \
  '        for metric in metrics_for(row, ceilings, results_only):' \
  $'        for metric in metrics_for(row, ceilings, results_only):\n            if metric == "instructions":\n                continue' \
  -- check_instruction_judge || fail "instruction judge mutation was not proven"
prove_mutation "an instruction row's spread limit is its own, not the noise term" "$HELPER" \
  '            spread_limit = INSTRUCTION_SPREAD if metric == "instructions" else 1 + 2 * noise[metric]' \
  '            spread_limit = 1 + noise[metric] * (1 if metric == "instructions" else 2)' \
  -- check_judge_fixtures || fail "instruction spread limit mutation was not proven"
prove_mutation "a row without a ceiling is reported, not failed" "$HELPER" \
  '                failure = verdict not in ("PASS", "NO CEILING")' \
  '                failure = verdict != "PASS"' -- check_missing_row || fail "missing-row mutation was not proven"
prove_mutation "the writer adds instruction rows only" "$HELPER" \
  '        if key not in ceilings and item["metric"] != "instructions" and not args.allow_time_rows:' \
  '        if False:' -- check_instruction_writer || fail "instruction-only mutation was not proven"
prove_mutation "a new row needs counts that repeat" "$HELPER" \
  '        elif key not in ceilings and item["metric"] == "instructions" and not repeats(row):' \
  '        elif False:' -- check_instruction_writer || fail "repeat mutation was not proven"
prove_mutation "instruction ratchet checks the first five runs" "$HELPER" \
  '                noisy = noisy or instruction_five_run_noisy(row)' \
  '                noisy = noisy or False' -- check_instruction_writer || fail "instruction spread mutation was not proven"
prove_mutation "writer cannot raise a ceiling" "$HELPER" 'kept = min(old, measured)' 'kept = measured' -- check_writer || fail "writer mutation was not proven"

echo "== 8. ceiling ratchet"
if [ "$runtime_ok" -eq 1 ] && [ "$counters" -eq 0 ]; then
  echo "  no cycle counts on this host: nothing to ratchet"
elif [ "$runtime_ok" -eq 1 ]; then
  if [ "$latency_ok" -eq 1 ]; then
    merge_measurements "$WORK/all.json" "$WORK/runtime.json" "$WORK/latency.json" || fail "could not combine measurements"
  else
    cp "$WORK/runtime.json" "$WORK/all.json" || fail "could not preserve measurements"
  fi
  if [ -f "$WORK/all.json" ] && { [ -n "${CI:-}" ] || [ "${NATIVE_SPEED_LOWER:-0}" = 1 ]; }; then
    if [ -n "${CI:-}" ]; then
      destination="$LOGDIR/native_speed.ceiling.proposed"
    else
      destination="$CEILING"
    fi
    if "$PY" "$HELPER" lower --ceiling "$CEILING" --measurements "$WORK/all.json" --write "$WORK/ceiling.new"; then
      cp "$WORK/ceiling.new" "$destination" || fail "could not write $destination"
      echo "  wrote $destination"
    else
      fail "ceiling ratchet refused the measurements"
    fi
  else
    echo "  ceiling unchanged"
  fi
else
  echo "  no runtime measurements to ratchet"
fi

if [ "$failed" -eq 0 ]; then
  echo "ALL NATIVE SPEED CHECKS PASSED!"
  exit 0
fi
echo "SOME NATIVE SPEED CHECKS FAILED"
exit 1
