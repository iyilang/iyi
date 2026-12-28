#!/usr/bin/env bash
# Builds the compile tool from a seed, requires its next two builds to be identical, and runs iyi's named tests.
#
#   bash bench/selfbuilt_tests.sh --seed <path> [--work <dir>] [<test file>...]
#
# Without test files, it runs the tests under test/ and bench/std_*_test.iyi, but for those that import std/budget: they ask
# for a build with -Diyi_count_allocs, and the compile tool takes no flags (bench/selfhost_tests_exercise.sh runs them). The
# work directory is kept when named; otherwise a temporary directory is removed at exit. A copied, broken bool test proves
# that a failed case is caught.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
setup_fail() { echo "selfbuilt: SETUP FAILURE: $*" >&2; exit 2; }
. "$REPO/bench/lib/host.sh" || exit 2
require_test_host || exit 2
. "$REPO/bench/lib/tripwire.sh" || exit 2

SEED=""
WORK_ARG=""
TESTS=()
TEST_COUNT=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --seed)
      [ "$#" -ge 2 ] && [ -n "$2" ] || setup_fail "--seed needs a path"
      SEED=$2; shift 2 ;;
    --work)
      [ "$#" -ge 2 ] && [ -n "$2" ] || setup_fail "--work needs a directory"
      WORK_ARG=$2; shift 2 ;;
    --)
      shift
      while [ "$#" -gt 0 ]; do TESTS+=("$1"); TEST_COUNT=$((TEST_COUNT + 1)); shift; done ;;
    -*) setup_fail "unknown option $1" ;;
    *) TESTS+=("$1"); TEST_COUNT=$((TEST_COUNT + 1)); shift ;;
  esac
done

echo "== 1. seed"
case "$HOST_ID" in
  linux-x86_64) TARGET_ARGS=(--target x86_64-unknown-linux-gnu) ;;
  darwin-arm64) TARGET_ARGS=() ;;
  windows-x86_64) TARGET_ARGS=(--target x86_64-pc-windows-msvc) ;;
  *) setup_fail "no self-built target for $HOST_ID" ;;
esac
[ -n "$PY" ] || setup_fail "Python is required"
[ -n "$SEED" ] && [ -f "$SEED" ] || setup_fail "seed file not found: ${SEED:-<missing>}"
SEED="$(cd "$(dirname "$SEED")" && pwd -P)/$(basename "$SEED")" || setup_fail "cannot resolve the seed path"
MANIFEST="$(dirname "$SEED")/seed.json"
[ -f "$MANIFEST" ] || setup_fail "seed metadata not found: $MANIFEST"
if ! metadata="$("$PY" - "$MANIFEST" <<'PY'
import json
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as source:
        data = json.load(source)
    fields = (data["host"], data["commit"], data.get("run_id") or "local", data["sha256"])
    if not all(isinstance(value, str) and value and "\n" not in value and "\r" not in value for value in fields):
        raise ValueError("host, commit, run ID and SHA-256 must be single-line strings")
    sys.stdout.buffer.write("\n".join(fields).encode("utf-8"))
except (OSError, ValueError, KeyError, TypeError) as error:
    print(error, file=sys.stderr)
    sys.exit(1)
PY
)"; then
  setup_fail "cannot read seed metadata: $MANIFEST"
fi
SEED_HOST="${metadata%%$'\n'*}"
metadata="${metadata#*$'\n'}"
SEED_COMMIT="${metadata%%$'\n'*}"
metadata="${metadata#*$'\n'}"
SEED_RUN="${metadata%%$'\n'*}"
SEED_SHA="${metadata#*$'\n'}"
[ "$SEED_HOST" = "$HOST_ID" ] || setup_fail "seed host $SEED_HOST does not match $HOST_ID"

sha256_of() {
  "$PY" - "$1" <<'PY'
import hashlib
import sys

h = hashlib.sha256()
with open(sys.argv[1], "rb") as source:
    for chunk in iter(lambda: source.read(1024 * 1024), b""):
        h.update(chunk)
sys.stdout.write(h.hexdigest())
PY
}
seed_sha="$(sha256_of "$SEED")" || setup_fail "cannot hash seed: $SEED"
[ "$seed_sha" = "$SEED_SHA" ] || setup_fail "seed digest does not match $MANIFEST"
printf 'seed: %s (sha256 %s, host %s, commit %s)\n' "$SEED" "$seed_sha" "$SEED_HOST" "$SEED_COMMIT"

TEMP_WORK=""
if [ -n "$WORK_ARG" ]; then
  mkdir -p "$WORK_ARG" || setup_fail "cannot create work directory: $WORK_ARG"
  WORK="$(cd "$WORK_ARG" && pwd -P)" || setup_fail "cannot enter work directory: $WORK_ARG"
else
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-selfbuilt.XXXXXX")" || setup_fail "cannot create a temporary work directory"
  TEMP_WORK=$WORK
fi
cleanup() { if [ -n "$TEMP_WORK" ]; then rm -rf "$TEMP_WORK"; fi; }
trap cleanup EXIT
mkdir -p "$WORK/a" "$WORK/b" "$WORK/c" "$WORK/t" "$WORK/neg/bench" || setup_fail "cannot create paths under $WORK"
for directory in "$WORK" "$WORK/a" "$WORK/b" "$WORK/c" "$WORK/t" "$WORK/neg/bench"; do
  probe="$directory/.selfbuilt-write-$$"
  ( : > "$probe" ) 2>/dev/null || setup_fail "cannot write to $directory"
  rm -f "$probe" || setup_fail "cannot remove $probe"
done

cd "$REPO" || setup_fail "cannot enter $REPO"
export IYI_PATH="$(native_path "$REPO/src")"
unset CRYSTAL_PATH IYI_OPTS CRYSTAL_OPTS IYI_TEST_RUN IYI_TEST_REPORT TYPE_ID_STREAMS_CHILD
TRIPWIRE_TOOLS="$TRIPWIRE_TOOLS crystal iyi"
tripwire_setup "$WORK/deny" "$WORK/external.log" || setup_fail "cannot set up the external tool check"
export PATH="$TRIPWIRE_PATH:$PATH"

TOOL="iyi-compile-native$EXE"
if [ "$HOST_OS" = windows ]; then
  # The archive and its digest use the same entry name on every host.
  cp "$SEED" "$WORK/seed.exe" || setup_fail "cannot prepare the Windows seed"
  SEED="$WORK/seed.exe"
fi

ROOT=src/compiler/tools/compile_native.iyi
STAGE_PHASE=none
STAGE_LOG=""
STAGE_SHA=none

# Each stage writes the same basename because the Darwin linker signs that name into the executable.
stage() {
  local label=$1 builder=$2 directory out rc=0 start elapsed sha
  directory="$WORK/$(printf '%s' "$label" | tr 'A-Z' 'a-z')"
  out="$directory/$TOOL"
  STAGE_LOG="$directory/build.log"
  rm -f "$out" || setup_fail "cannot replace $out"
  : > "$STAGE_LOG" || setup_fail "cannot write $STAGE_LOG"
  start=$SECONDS
  "$builder" "$ROOT" -o "$(native_path "$out")" ${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"} --pipeline typed --prelude --probe-phase \
    >"$STAGE_LOG" 2>&1 || rc=$?
  elapsed=$((SECONDS - start))
  STAGE_PHASE="$(awk '/^\[phase\] / { p = $2; sub(/:$/, "", p) } /^reached:/ { p = $2 } END { print (p == "" ? "none" : p) }' "$STAGE_LOG")"
  if [ "$rc" = 0 ] && [ ! -x "$out" ]; then rc=1; fi
  sha=none
  if [ -f "$out" ]; then sha="$(sha256_of "$out")" || setup_fail "cannot hash $out"; fi
  STAGE_SHA=$sha
  printf 'stage %s: rc=%s phase=%s seconds=%s sha256=%s\n' "$label" "$rc" "$STAGE_PHASE" "$elapsed" "$sha"
  [ "$rc" = 0 ]
}

echo "== 2. the branch's compile tool, built by the seed and then by itself twice"
if ! stage A "$SEED"; then
  echo "SEED CANNOT BUILD THIS TREE: the seed from run $SEED_RUN ($SEED_COMMIT) stopped at phase $STAGE_PHASE building $ROOT:"
  sed -n '1,20p' "$STAGE_LOG"
  echo "Check the build log before choosing another seed with IYI_SEED_RUN."
  exit 1
fi
for label in B C; do
  case "$label" in B) builder="$WORK/a/$TOOL" ;; C) builder="$WORK/b/$TOOL" ;; esac
  if ! stage "$label" "$builder"; then
    echo "FAIL: stage $label could not build $ROOT:"
    sed -n '1,20p' "$STAGE_LOG"
    exit 1
  fi
  if [ "$label" = B ]; then fixed_sha=$STAGE_SHA; fi
done
if ! cmp -s "$WORK/b/$TOOL" "$WORK/c/$TOOL"; then
  echo "NO FIXED POINT: stage B and stage C differ"
  echo "  sizes: stage B $(wc -c < "$WORK/b/$TOOL" | tr -d '[:space:]'), stage C $(wc -c < "$WORK/c/$TOOL" | tr -d '[:space:]') bytes"
  cmp -l "$WORK/b/$TOOL" "$WORK/c/$TOOL" > "$WORK/comparison.txt" 2>/dev/null
  echo "  differing bytes: $(wc -l < "$WORK/comparison.txt" | tr -d '[:space:]') (a size difference counts only the common prefix)"
  echo "  first differing offsets (0-based, hex: stage B byte, stage C byte):"
  sed -n '1,16p' "$WORK/comparison.txt" | \
    awk 'function oct(s, v, i) { v = 0; for (i = 1; i <= length(s); i++) v = v * 8 + substr(s, i, 1); return v }
      { printf "    0x%08x: %02x %02x\n", $1 - 1, oct($2), oct($3) }'
  exit 1
fi
bytes="$(wc -c < "$WORK/b/$TOOL" | tr -d '[:space:]')"
echo "FIXED POINT: stage B and stage C are byte-identical ($bytes bytes, sha256 $fixed_sha)"

# The timeout applies to the test executable, including when it waits for input.
run_executable() {
  "$PY" - "$1" "$2" <<'PY'
import subprocess
import sys

with open(sys.argv[1], "w", encoding="utf-8") as output:
    try:
        result = subprocess.run([sys.argv[2]], stdin=subprocess.DEVNULL, stdout=output,
                                stderr=subprocess.STDOUT, timeout=60)
        sys.exit(result.returncode)
    except subprocess.TimeoutExpired:
        print("test timed out after 60 seconds", file=output)
        sys.exit(124)
    except OSError as error:
        print(error, file=output)
        sys.exit(126)
PY
}

echo "== 3. tests, on the self-built tool (iyi test is not used: the port cannot build its own command entry, src/compiler/SELFCOMPILE.md)"
if [ "$TEST_COUNT" = 0 ]; then
  if ! "$PY" - > "$WORK/discovered-tests" <<'PY'
import glob
import os
import sys

def fail(error):
    raise error

files = []
if os.path.isdir("test"):
    for root, dirs, names in os.walk("test", followlinks=False, onerror=fail):
        dirs[:] = sorted(name for name in dirs if not name.startswith(".") and name != "lib"
                         and not os.path.islink(os.path.join(root, name))
                         and not os.path.isfile(os.path.join(root, name, "iyi.mod")))
        for name in names:
            stem, extension = os.path.splitext(name)
            if extension.lower() == ".iyi" and stem.endswith("_test"):
                files.append(os.path.join(root, name))
if not files:
    sys.exit("no language tests under test/")
for path in sorted(files) + sorted(glob.glob("bench/std_*_test.iyi")):
    sys.stdout.buffer.write(os.fsencode(path.replace(os.sep, "/")) + b"\0")
PY
  then
    setup_fail "cannot discover test files"
  fi
  while IFS= read -r -d '' file; do
    TESTS+=("$file")
    TEST_COUNT=$((TEST_COUNT + 1))
  done < "$WORK/discovered-tests"
fi
if [ "$TEST_COUNT" = 0 ]; then
  echo "FAIL: no test files were found"
  exit 1
fi

failed=0
cases=0
passed=0
left_out=0
index=0
for file in ${TESTS[@]+"${TESTS[@]}"}; do
  if grep -q '^import std/budget' "$file"; then
    echo "left out: $file: it asks for a build that counts allocations, and the compile tool takes no flags"
    left_out=$((left_out + 1))
    continue
  fi
  index=$((index + 1))
  test_dir="$WORK/t/$index"
  mkdir -p "$test_dir" || setup_fail "cannot create $test_dir"
  executable="$test_dir/$(basename "$file" .iyi)$EXE"
  build_log="$test_dir/build.log"
  output="$test_dir/output.log"
  rm -f "$executable" || setup_fail "cannot replace $executable"
  if ! "$WORK/c/$TOOL" "$file" -o "$(native_path "$executable")" ${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"} \
       --pipeline typed --prelude --probe-phase >"$build_log" 2>&1; then
    echo "FAIL: $file: the self-built tool could not build it"
    sed -n '1,20p' "$build_log"
    failed=1
    continue
  fi
  if [ ! -x "$executable" ]; then
    echo "FAIL: $file: the self-built tool did not write an executable"
    failed=1
    continue
  fi
  rc=0
  run_executable "$output" "$executable" || rc=$?
  if [ "$rc" != 0 ]; then
    echo "FAIL: $file: test exited $rc"
    cat "$output"
    failed=1
    continue
  fi
  if ! validation="$("$PY" - "$file" "$output" <<'PY'
from collections import Counter
import json
import re
import sys

try:
    with open(sys.argv[1], encoding="utf-8") as source:
        text = source.read()
    with open(sys.argv[2], encoding="utf-8") as output:
        lines = output.read().splitlines()
    cases = [json.loads(match.group(1)) for match in re.finditer(r'^\s*(?:test|for_all)\s+("(?:[^"\\]|\\.)*")', text, re.MULTILINE)]
    if not cases:
        raise ValueError('no test " or for_all " line names a case')
    actual = [line[5:] for line in lines if line.startswith("ok - ")]
    if Counter(actual) != Counter(cases):
        raise ValueError("case verdicts do not match the named cases")
    if any(line.startswith(("FAIL - ", "skip - ")) for line in lines):
        raise ValueError("a case failed or was skipped")
    expected = f"{len(cases)} named tests: {len(cases)} passed, 0 failed"
    verdicts = [line for line in lines if re.match(r"^\d+ named tests:", line)]
    if not verdicts or verdicts[-1] != expected:
        raise ValueError("the last verdict does not report every case passed")
    sys.stdout.write(expected)
except (OSError, ValueError) as error:
    print(error)
    sys.exit(1)
PY
)"; then
    echo "FAIL: $file: $validation"
    cat "$output"
    failed=1
    continue
  fi
  count="${validation%% *}"
  cases=$((cases + count))
  passed=$((passed + 1))
  echo "ok: $file: $validation"
done

echo "== 4. the check can fail"
negative_source="$WORK/neg/bench/std_bool_test.iyi"
if ! "$PY" - "$REPO/bench/std_bool_test.iyi" "$negative_source" <<'PY'
from pathlib import Path
import sys

source, destination = map(Path, sys.argv[1:])
old = 'assert_eq false, true & false, "and"'
new = 'assert_eq true, true & false, "and"'
try:
    text = source.read_text(encoding="utf-8")
    if text.count(old) != 1:
        raise ValueError("the assertion to break is absent or occurs more than once")
    destination.write_text(text.replace(old, new, 1), encoding="utf-8")
except (OSError, ValueError) as error:
    print(f"NOT CAUGHT: {error}")
    sys.exit(1)
PY
then
  failed=1
else
  negative_exe="$WORK/neg/std_bool_test$EXE"
  negative_build="$WORK/neg/build.log"
  negative_output="$WORK/neg/output.log"
  rm -f "$negative_exe" || setup_fail "cannot replace $negative_exe"
  if ! (cd "$WORK/neg" && "$WORK/c/$TOOL" bench/std_bool_test.iyi -o "$(native_path "$negative_exe")" \
        ${TARGET_ARGS[@]+"${TARGET_ARGS[@]}"} --pipeline typed --prelude --probe-phase >"$negative_build" 2>&1); then
    echo "NOT CAUGHT: the broken bool test did not build"
    sed -n '1,20p' "$negative_build"
    failed=1
  else
    rc=0
    run_executable "$negative_output" "$negative_exe" || rc=$?
    if [ "$rc" = 1 ] && tr -d '\r' < "$negative_output" > "$WORK/neg/verdict" && \
       grep -qxF 'FAIL - operators' "$WORK/neg/verdict" && grep -qxF 'ok - hash' "$WORK/neg/verdict" && \
       grep -qxF '2 named tests: 1 passed, 1 failed' "$WORK/neg/verdict"; then
      echo 'caught: a broken assertion in std_bool_test fails the case "operators"'
    else
      echo "NOT CAUGHT: the broken bool test did not report the expected failed case (exit $rc)"
      cat "$negative_output"
      failed=1
    fi
  fi
fi

if tripwire_fired "$WORK/external.log"; then
  cat "$WORK/external.log"
  echo 'FAIL: an external tool ran during the seeded build or tests'
  exit 1
fi
[ "$failed" = 0 ] || exit 1
echo "== The self-built compiler passed $passed test files ($cases named cases, $left_out files left out) on $HOST_ID without external build tools"
