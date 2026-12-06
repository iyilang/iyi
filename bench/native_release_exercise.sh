#!/usr/bin/env bash
# native_release: programs built at the release tier compute what the hosted compiler's --release builds compute.
#
#   1. the hosted compiler builds stage one (src/compiler/stage1.iyi), with --release
#   2. every bench/fixtures/native_release/*.iyi program is built three times with --release: by the hosted compiler
#      (LLVM), and by stage one under each register allocator (IYI_NATIVE_REGALLOC=linear, the default, and pin, the
#      reference). The three executables must give the same stdout and exit status.
#   3. mutation proofs: three wrong optimizations change what a twin prints: a wrong fold (`x ^ x` folded to one,
#      compiler/ir/opt/simplify), a store that no longer invalidates earlier loads (compiler/ir/opt/cse), and the
#      false edge of a signed `<` read as `>` instead of `>=` (compiler/ir/opt/prove). A proof counts when both
#      programs exit by themselves: a twin killed by a signal is an invalid proof, not a caught one.
#
# The fixtures: calls dispatched over many subclasses, a `case` over constant arms chosen at run time, array, hash
# and field loads around stores (one store made through a closure), a field read again after a store through a
# second reference to its object, arithmetic identities at the 64-bit boundaries, a count over a tree of nilable
# nodes, signed 32-bit comparisons at their boundaries, an equality tested on the false edge of a signed `<`, and a
# def that reads the `release` compile-time flag, which `--release` sets in both compilers.
#
# It builds and runs darwin arm64 executables, so it measures on macOS arm64 only; every other host reports itself
# host-limited and exits 0.
#
#   bash bench/native_release_exercise.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
. "$REPO/bench/lib/host.sh" || exit 1
. "$REPO/bench/lib/mutation.sh" || exit 1
require_test_host || exit 1
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_OPTS IYI_NATIVE_REGALLOC
export LC_ALL=C
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-release.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
export IYI_CACHE_DIR="$WORK/cache"
trap 'exit 130' INT
trap 'exit 143' TERM
IYI="$REPO/bin/iyi"
SOURCE="$REPO/src/compiler/stage1.iyi"
STAGE1="$WORK/iyi-stage1"
FIX="$REPO/bench/fixtures/native_release"
failed=0
fail() { echo "FAIL: $*" >&2; failed=1; }

build() {
  local compiler="$1" source="$2" output="$3" log="$4"
  "$compiler" build --release -o "$(native_path "$output")" "$(native_path "$source")" >"$log" 2>&1
}

# Status 1 means an observed stdout or exit-status difference between two programs that both exited by
# themselves. A timeout, a program that cannot be launched and a program killed by a signal are status 2: a failed
# twin in section 2, and in section 3 an invalid proof.
compare_twins() {
  "$PY" - "$1" "$2" <<'PY'
import subprocess, sys
try:
    hosted = subprocess.run([sys.argv[1]], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=300)
    native = subprocess.run([sys.argv[2]], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=300)
except (OSError, subprocess.TimeoutExpired) as exc:
    print('cannot run release twin:', exc, file=sys.stderr)
    sys.exit(2)
for side, run in (('hosted', hosted), ('native', native)):
    if run.returncode < 0:
        print('the %s release twin was killed by signal %d' % (side, -run.returncode), file=sys.stderr)
        sys.exit(2)
if hosted.stdout != native.stdout or hosted.returncode != native.returncode:
    print('decisive: both exited by themselves: hosted exit %s stdout %r, native exit %s stdout %r' %
          (hosted.returncode, hosted.stdout, native.returncode, native.stdout))
    sys.exit(1)
PY
}

check_wrong_code() {
  local mutant="$WORK/mutant-stage1" source name rc
  if ! build "$IYI" "$SOURCE" "$mutant" "$WORK/mutant-build.log"; then
    cat "$WORK/mutant-build.log"; return 2
  fi
  for source in "$FIX"/*.iyi; do
    [ -f "$source" ] || return 2
    name=$(basename "$source" .iyi)
    if ! IYI_NATIVE_REGALLOC=linear build "$mutant" "$source" "$WORK/$name.mutant" "$WORK/$name.mutant.log"; then
      cat "$WORK/$name.mutant.log"; return 2
    fi
    rc=0
    compare_twins "$WORK/$name.hosted" "$WORK/$name.mutant" || rc=$?
    [ "$rc" -ne 1 ] || return 1
    [ "$rc" -eq 0 ] || return 2
  done
  return 0
}

if [ "$HOST_ID" != darwin-arm64 ]; then
  host_limited 'native release twins require macOS arm64'
  exit 0
fi

echo '== 1. build the self-hosted compiler'
if ! build "$IYI" "$SOURCE" "$STAGE1" "$WORK/stage1.log"; then
  fail 'hosted compiler could not build stage1'; cat "$WORK/stage1.log"
  exit 1
fi

echo '== 2. hosted and native release twins'
checked=0
for source in "$FIX"/*.iyi; do
  [ -f "$source" ] || { fail 'no native release fixtures'; break; }
  name=$(basename "$source" .iyi)
  if ! build "$IYI" "$source" "$WORK/$name.hosted" "$WORK/$name.hosted.log"; then
    fail "$name hosted build"; cat "$WORK/$name.hosted.log"; continue
  fi
  for allocator in linear pin; do
    if ! IYI_NATIVE_REGALLOC="$allocator" build "$STAGE1" "$source" "$WORK/$name.$allocator" "$WORK/$name.$allocator.log"; then
      fail "$name $allocator build"; cat "$WORK/$name.$allocator.log"; continue
    fi
    rc=0
    compare_twins "$WORK/$name.hosted" "$WORK/$name.$allocator" || rc=$?
    if [ "$rc" -ne 0 ]; then
      fail "$name $allocator twin differs or could not run (exit $rc)"
    else
      echo "  $name $allocator: stdout and exit match hosted"
      checked=$((checked + 1))
    fi
  done
done
echo "  checked $checked release twins"

echo '== 3. wrong-optimization mutations'
prove_mutation 'S1: x ^ x folded to one changes what a release twin prints' "$REPO/src/compiler/ir/opt/simplify.iyi" \
  $'      return a if zero_b\n      return @builder.const_int(inst.type, 0_i64) if same && !pointer_derived?(a)\n    when Op::Shl, Op::LShr, Op::AShr' \
  $'      return a if zero_b\n      return @builder.const_int(inst.type, 1_i64) if same && !pointer_derived?(a)\n    when Op::Shl, Op::LShr, Op::AShr' \
  -- check_wrong_code || fail 'release twin wrong-fold mutation was not caught'
prove_mutation 'C1: a store that leaves earlier loads valid changes what a release twin prints' "$REPO/src/compiler/ir/opt/cse.iyi" \
  '        version = @boundaries[inst] # mutation CSE-store: invalidate loads at each store' \
  '        version = @entry_version[block] # mutation CSE-store: invalidate loads at each store' \
  -- check_wrong_code || fail 'release twin CSE-store mutation was not caught'
prove_mutation 'P1: the false edge of a signed < read as > changes what a release twin prints' "$REPO/src/compiler/ir/opt/prove.iyi" \
  '  return IntPredicate::SGE.value.to_i64 if pred == IntPredicate::SLT.value.to_i64' \
  '  return IntPredicate::SGT.value.to_i64 if pred == IntPredicate::SLT.value.to_i64' \
  -- check_wrong_code || fail 'release twin prove-inverse mutation was not caught'

if [ "$failed" -eq 0 ]; then
  echo 'ALL NATIVE RELEASE CHECKS PASSED!'
  exit 0
fi
echo 'SOME NATIVE RELEASE CHECKS FAILED'
exit 1
