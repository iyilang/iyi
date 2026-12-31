#!/usr/bin/env bash
# Run the language tests on both compilers and prove their checks can fail.
set -u

REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then echo 'a functional Python interpreter is required' >&2; exit 1; fi
. "$REPO/bench/lib/mutation.sh"
. "$REPO/bench/lib/tripwire.sh"

WORK="$(mktemp -d)" || exit 1
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
BOOTSTRAP="$REPO/bin/iyi"
STAGE1="$REPO/.build/iyi-stage1-tests$EXE"
ENTRY="$REPO/src/compiler/stage1.iyi"
ORIGINAL_PATH="$PATH"
mkdir -p "$WORK/tmp" "$WORK/tripwire"
tripwire_setup "$WORK/tripwire" "$WORK/tripwire.log" || exit 1
if [ "$HOST_OS" = darwin ] && command -v brew >/dev/null 2>&1; then
  LIBRARY_PATH="$(brew --prefix bdw-gc)/lib${LIBRARY_PATH:+:$LIBRARY_PATH}"
  export LIBRARY_PATH
fi
export IYI_CACHE_DIR="${IYI_CACHE_DIR:-$WORK_NATIVE/cache}"
cd "$REPO" || exit 1

run_hosted() {
  local arg
  local -a args=()
  for arg in "$@"; do
    case "$arg" in "$REPO"/*|"$WORK"/*) arg="$(native_path "$arg")" || return 2 ;; esac
    args+=("$arg")
  done
  env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS \
    -u IYI_DAEMON_SOCKET -u CRYSTAL_DAEMON_SOCKET \
    TMPDIR="$WORK_NATIVE/tmp" PATH="$ORIGINAL_PATH" "$BOOTSTRAP" "${args[@]}"
}

run_port() {
  local arg
  local -a args=()
  for arg in "$@"; do
    case "$arg" in "$REPO"/*|"$WORK"/*) arg="$(native_path "$arg")" || return 2 ;; esac
    args+=("$arg")
  done
  env -u IYI_PATH -u CRYSTAL_PATH -u IYI_OPTS -u CRYSTAL_OPTS \
    TMPDIR="$WORK_NATIVE/tmp" PATH="$TRIPWIRE_PATH:$ORIGINAL_PATH" "$STAGE1" "${args[@]}"
}

fail() {
  echo "FAIL: $1" >&2
  exit 1
}

echo '== 0. Ledger'
"$PY" bench/test_ledger.py || fail 'ledger'

echo '== 1. Hosted run'
"$PY" - "$WORK/files" <<'PY' || exit 1
import os
import sys
from pathlib import Path

files = []
seen = set()
for directory, dirs, names in os.walk("test", followlinks=False):
    root = Path(directory)
    dirs[:] = sorted(name for name in dirs if not name.startswith(".") and name != "lib"
                     and not (root / name).is_symlink()
                     and not (root / name / "iyi.mod").is_file())
    for name in sorted(names):
        path = root / name
        if path.suffix.lower() == ".iyi" and path.stem.endswith("_test") and path.is_file():
            real = os.path.normcase(os.path.realpath(path))
            if real not in seen:
                files.append(path.as_posix())
                seen.add(real)
if not files:
    sys.exit("no test files discovered")
# Bytes, not text: text mode on Windows ends each line with CRLF, and `read -r` would keep the CR in the path.
Path(sys.argv[1]).write_bytes("".join(path + "\n" for path in files).encode("utf-8"))
PY
files_count=$(wc -l < "$WORK/files" | tr -d '[:space:]')
printf '%s passed, 0 failed\n' "$files_count" > "$WORK/expected"
if ! run_hosted test test/ > "$WORK/hosted.out" 2> "$WORK/hosted.err"; then
  cat "$WORK/hosted.out" "$WORK/hosted.err"
  fail 'hosted test command'
fi
cat "$WORK/hosted.out"
cmp -s "$WORK/expected" "$WORK/hosted.out" && [ ! -s "$WORK/hosted.err" ] || fail 'hosted summary differs'

echo '== 2. Host check'
case "$HOST_ID" in
  darwin-arm64|linux-x86_64|windows-x86_64) echo "  supported: $HOST_ID" ;;
  *) host_limited 'stage one cannot build programs on this host; sections 3 to 7 skipped'; exit 0 ;;
esac

echo '== 3. Build stage one'
export IYI_PATH="$REPO_NATIVE/src"
rm -f "$STAGE1"
if ! LLVM_CONFIG="$(native_path "$TRIPWIRE_PATH/llvm-config")" "$BOOTSTRAP" build \
    -o "$(native_path "$STAGE1")" "$(native_path "$ENTRY")" > "$WORK/build.log" 2>&1; then
  cat "$WORK/build.log"
  fail 'stage-one build'
fi
[ -x "$STAGE1" ] || fail 'stage-one executable is missing'
echo "  built .build/iyi-stage1-tests$EXE"

echo '== 3b. Reaching tests'
"$PY" bench/selfhost_test_reaching.py "$(native_path "$STAGE1")" "$(native_path "$REPO/.build/iyi$EXE")" || fail 'test reaching'

echo '== 4. Port identity'
rc=0
run_port migrate test > "$WORK/refusal.out" 2>&1 || rc=$?
cat "$WORK/refusal.out"
[ "$rc" -eq 1 ] && grep -Fq '`iyi migrate` was removed in 0.23.0, ' "$WORK/refusal.out" || fail 'stage-one identity'

echo '== 5. Port run'
if ! run_port test test/ > "$WORK/port.out" 2> "$WORK/port.err"; then
  cat "$WORK/port.out" "$WORK/port.err"
  fail 'port test command'
fi
cat "$WORK/port.out"
cmp -s "$WORK/hosted.out" "$WORK/port.out" && [ ! -s "$WORK/port.err" ] || fail 'port summary differs'

echo '== 6. Every named case'
while IFS= read -r file; do
  counted=()
  # `iyi test` gives a test of allocations the build that counts them.
  grep -q '^import std/budget' "$file" && counted=(-Diyi_count_allocs)
  for compiler in hosted port; do
    if [ "$compiler" = hosted ]; then
      run_hosted build ${counted[@]+"${counted[@]}"} "$file" -o "$WORK/$compiler$EXE" > "$WORK/$compiler.build" 2>&1
    else
      run_port build ${counted[@]+"${counted[@]}"} "$file" -o "$WORK/$compiler$EXE" > "$WORK/$compiler.build" 2>&1
    fi
    rc=$?
    if [ "$rc" -ne 0 ]; then cat "$WORK/$compiler.build"; fail "$compiler could not build $file"; fi
    env -u IYI_TEST_REPORT -u IYI_TEST_RUN -u TYPE_ID_STREAMS_CHILD \
      "$WORK/$compiler$EXE" > "$WORK/$compiler.cases" 2> "$WORK/$compiler.err"
    rc=$?
    if [ "$rc" -ne 0 ]; then cat "$WORK/$compiler.cases" "$WORK/$compiler.err"; fail "$compiler could not run $file"; fi
    # On macOS the frames of a panic follow its lines, at addresses no two programs share.
    if [ "$HOST_OS" = darwin ]; then
      grep -vE "^[0-9]+ +$compiler +0x[0-9a-f]+ .+ \+ [0-9]+\$" "$WORK/$compiler.err" > "$WORK/$compiler.other" || true
      mv "$WORK/$compiler.other" "$WORK/$compiler.err"
    fi
    # A test that asks for a budget to be broken has the panic's four lines there, each of them.
    if [ "${#counted[@]}" -gt 0 ]; then
      grep -vE '^(iyi: panic: assert_max_allocs failed|  expected: at most [0-9]+ (allocations|bytes)|    actual: [0-9]+ .*|  at .*[/\\]budget_test\.iyi:[0-9]+)$' "$WORK/$compiler.err" > "$WORK/$compiler.other" || true
      mv "$WORK/$compiler.other" "$WORK/$compiler.err"
    fi
    # So has a test that asks a property to fail: the same lines from both compilers.
    if grep -q '^import std/property' "$file"; then
      cp "$WORK/$compiler.err" "$WORK/$compiler.asked"
      grep -vE '^(iyi: panic: (property "nothing to check" checked nothing: .*|no such value)|property "broken": its generator panics on case [0-9]+ of 100|  at .*[/\\]property_test\.iyi:[0-9]+)$' "$WORK/$compiler.err" > "$WORK/$compiler.other" || true
      mv "$WORK/$compiler.other" "$WORK/$compiler.err"
      [ "$compiler" = hosted ] || cmp -s "$WORK/hosted.asked" "$WORK/port.asked" || { diff "$WORK/hosted.asked" "$WORK/port.asked"; fail "the panics asked for differ for $file"; }
    fi
    [ ! -s "$WORK/$compiler.err" ] || { cat "$WORK/$compiler.err"; fail "$compiler wrote to stderr for $file"; }
  done
  cmp -s "$WORK/hosted.cases" "$WORK/port.cases" || { diff -u "$WORK/hosted.cases" "$WORK/port.cases"; fail "output differs for $file"; }
  "$PY" - "$file" "$WORK/hosted.cases" <<'PY' || exit 1
import re
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(encoding="utf-8")
names = re.findall(r'^(?:test|for_all) "([^"\n]+)"', source, re.M)
lines = Path(sys.argv[2]).read_text(encoding="utf-8").splitlines()
if not names or any(lines.count("ok - " + name) != 1 for name in names):
    sys.exit(f"missing or repeated named verdict in {sys.argv[1]}")
expected = f"{len(names)} named tests: {len(names)} passed, 0 failed"
if not lines or lines[-1] != expected:
    sys.exit(f"wrong named-test summary in {sys.argv[1]}")
PY
  echo "  $file: identical output"
  cat "$WORK/hosted.cases"
done < "$WORK/files"
if tripwire_fired "$WORK/tripwire.log"; then cat "$WORK/tripwire.log"; fail 'port called an external build tool'; fi
echo '  port builds did not call external build tools'

echo '== 7. Negative controls'
check_range_mutation() {
  local compiler rc ok_count expected_ok
  expected_ok=$("$PY" -c 'from pathlib import Path; print(sum(line.startswith("test ") for line in Path("test/language/case_equality_test.iyi").read_text(encoding="utf-8").splitlines()) - 1)') || return 2
  for compiler in hosted port; do
    rc=0
    if [ "$compiler" = hosted ]; then
      run_hosted test test/language/case_equality_test.iyi > "$WORK/mutant.out" 2> "$WORK/mutant.err" || rc=$?
    else
      run_port test test/language/case_equality_test.iyi > "$WORK/mutant.out" 2> "$WORK/mutant.err" || rc=$?
    fi
    ok_count=$(grep -c '^[[:space:]]*ok - ' "$WORK/mutant.out" || true)
    if [ "$rc" -ne 1 ] || ! grep -Fxq 'test/language/case_equality_test.iyi: fail' "$WORK/mutant.out" ||
       ! grep -Fq 'FAIL - matches a range arm by inclusion' "$WORK/mutant.out" ||
       [ "$ok_count" -ne "$expected_ok" ] || ! grep -q '^0 passed, 1 failed' "$WORK/mutant.out"; then
      echo "$compiler mutation returned $rc with $ok_count passing cases; expected $expected_ok"
      cat "$WORK/mutant.out" "$WORK/mutant.err"
      return 2
    fi
  done
  if tripwire_fired "$WORK/tripwire.log"; then cat "$WORK/tripwire.log"; return 2; fi
  echo 'decisive: the changed range assertion failed with the expected report'
  return 1
}

check_ledger_mutation() {
  local rc=0
  "$PY" bench/test_ledger.py > "$WORK/ledger-mutant.out" 2>&1 || rc=$?
  if [ "$rc" -ne 1 ] || ! grep -Fq 'expected one unskipped case in test/language/type_id_dispatch_test.iyi' "$WORK/ledger-mutant.out"; then
    cat "$WORK/ledger-mutant.out"
    return 2
  fi
  echo 'decisive: the ledger rejected a renamed case'
  return 1
}

check_ledger_copy_mutation() {
  local rc=0
  "$PY" bench/test_ledger.py > "$WORK/ledger-mutant.out" 2>&1 || rc=$?
  if [ "$rc" -ne 1 ] || ! grep -Fq 'example remains in spec/compiler/codegen/and_spec.cr' "$WORK/ledger-mutant.out"; then
    cat "$WORK/ledger-mutant.out"
    return 2
  fi
  echo 'decisive: the ledger rejected a moved example copied back into another spec file'
  return 1
}

prove_mutation 'range assertion' "$REPO/test/language/case_equality_test.iyi" \
  '["high", "low"]' '["low", "high"]' -- check_range_mutation || fail 'range mutation'
prove_mutation 'ledger case name' "$REPO/test/language/type_id_dispatch_test.iyi" \
  'writes nothing ahead of a program' 'renamed output case' -- check_ledger_mutation || fail 'ledger mutation'
prove_mutation 'ledger example copied back' "$REPO/spec/compiler/codegen/and_spec.cr" \
  'describe "Code gen: and" do' 'describe "Code gen: and" do
  it "matches a range arm by inclusion", tags: %w[slow] do
  end' -- check_ledger_copy_mutation || fail 'ledger copy mutation'
echo 'SELFHOST TESTS PASSED'
