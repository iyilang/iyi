#!/usr/bin/env bash
# The functions the lowering hands to the threads while it makes the others (lower/preempt `hand_over`,
# native/driver NativeStream): a whole program's output does not depend on how many threads took them, or whether any did.
# bench/native_parallel_exercise.sh holds the threads' side with a module of its own.
#
# 1. The hosted compiler builds the tool (src/compiler/tools/compile_native.iyi).
# 2. bench/fixtures/native_stream/probe.iyi for x86_64 Linux, aarch64 darwin and x86_64 Windows: every file the tool writes
#    (the executable, and the .dwarf or .pdb beside it) is the same bytes at 1, 2, 8 and 24 threads. So is late_word.iyi,
#    with a prelude of its own, whose first function needs a check before the module has what the check names.
# 3. On a host it is built for, the program prints what it computes.
# 4. The proofs: what the lowering writes in a function after the threads have it.
#
#   bench/native_stream_exercise.sh
set -uo pipefail
export LC_ALL=C
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
if [ -z "$PY" ]; then
  echo "a functional Python interpreter is required" >&2
  exit 1
fi
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_COMPILER_THREADS IYI_WORKERS IYI_OPTS IYI_GC_GROWTH
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-stream.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export IYI_CACHE_DIR="$(native_path "$WORK/cache")"
failed=0
fail() { echo "FAIL: $*"; failed=1; }
. bench/lib/bounded_run.sh
. bench/lib/mutation.sh

TOOL="$WORK/tool$EXE"
FIX=bench/fixtures/native_stream
build_tool() {
  ./bench/lib/hosted build -o "$(native_path "$1")" "$(native_path src/compiler/tools/compile_native.iyi)" >"$1.log" 2>&1
}

# compiled TOOL PROGRAM TARGET THREADS: the program built into $WORK/out/THREADS, always under one name: a linker signs or
# names the file it writes. At most 300 seconds.
compiled() {
  local tool=$1 program=$2 target=$3 threads=$4 dir="$WORK/out/$4" path="$REPO/src"
  [ -d "$FIX/$program/iyi" ] && path="$REPO/$FIX/$program"
  rm -rf "$dir"
  mkdir -p "$dir"
  IYI_PATH="$(native_path "$path")" IYI_COMPILER_THREADS=$threads bounded_run 300 "$tool" "$WORK/run" \
    "$(native_path "$FIX/$program.iyi")" -o "$(native_path "$dir/$program")" --target "$target" --pipeline typed --prelude &&
    [ "$(cat "$WORK/run.status")" = 0 ] && return 0
  echo "$program for $target at $threads threads: status $(cat "$WORK/run.status" 2>/dev/null)"
  tail -5 "$WORK/run.out" "$WORK/run.err"
  return 1
}

# one_output TOOL PROGRAM TARGET THREADS...: what the tool writes at each number of threads is what it writes at one.
one_output() {
  local tool=$1 program=$2 target=$3 threads
  shift 3
  compiled "$tool" "$program" "$target" 1 || return 1
  for threads in "$@"; do
    compiled "$tool" "$program" "$target" "$threads" || return 1
    diff -r "$WORK/out/1" "$WORK/out/$threads" >/dev/null ||
      { echo "$program for $target: the output of $threads threads is not the output of 1"; return 1; }
  done
}

echo "== 1. build the tool"
build_tool "$TOOL" || { cat "$TOOL.log"; echo "the tool does not build"; exit 1; }

echo "== 2. one output at any number of threads"
for target in x86_64-unknown-linux-gnu aarch64-apple-darwin x86_64-pc-windows-msvc; do
  for program in probe late_word; do
    one_output "$TOOL" "$program" "$target" 2 8 24 || fail "the output depends on the threads"
  done
done

echo "== 3. the program runs"
case "$HOST_ID" in
  linux-x86_64) target=x86_64-unknown-linux-gnu ;;
  darwin-arm64) target=aarch64-apple-darwin ;;
  windows-x86_64) target=x86_64-pc-windows-msvc ;;
  *) target= ;;
esac
if [ -z "$target" ]; then
  echo "host-limited: the native back end builds no program for $HOST_ID"
elif compiled "$TOOL" probe "$target" 8; then
  cp "$WORK/out/8/probe" "$WORK/probe$EXE" && chmod +x "$WORK/probe$EXE"
  bounded_run 60 "$WORK/probe$EXE" "$WORK/run"
  printf '6\nfalse true 10 -4\n12 -1 12,x 14 3312\n' >"$WORK/run.want"
  [ "$(cat "$WORK/run.status" 2>/dev/null)" = 0 ] && tr -d '\r' <"$WORK/run.out" | cmp -s - "$WORK/run.want" ||
    { cat "$WORK/run.out" "$WORK/run.err"; fail "the program does not print what it computes"; }
else
  fail "the program does not build"
fi

echo "== 4. mutation proofs"
MUTANT="$WORK/mutant$EXE"
mutant_check() {
  build_tool "$MUTANT" || { cat "$MUTANT.log"; echo "the mutant does not build"; return 2; }
  one_output "$MUTANT" "$1" x86_64-unknown-linux-gnu 8
}
proof() { prove_mutation "$@" || failed=1; }
PREEMPT=src/compiler/lower/preempt.iyi
# The loops get their checks at the module's end here, so what is wrong shows in a function a thread has read by then. The copy
# sleeps a millisecond at each function: on a runner with one free core the threads had read none, and it passed.
proof "a function is handed over before its loops have their checks" "$PREEMPT" \
  '    check_loops(low, fn)
  end
  low.handed_over[fn] = true
  sink.take(fn)' '  end
  low.handed_over[fn] = true
  sink.take(fn)
  sleep(1)' -- mutant_check probe
proof "a function on a cycle is not compiled again when its entry gets its check" "$PREEMPT" \
  '  low.late_entries.each { |fn| check_entry(low, fn) }
  low.late_entries' '  low.late_entries.each { |fn| check_entry(low, fn) }
  [] of Function' -- mutant_check probe
proof "a function is handed over whether or not the module has what its checks name" "$PREEMPT" \
  '    return unless checks_named?(low)' '    checks_named?(low)' -- mutant_check late_word

if [ "$failed" -ne 0 ]; then
  echo "SOME NATIVE STREAM CHECKS FAILED"
  exit 1
fi
echo "ALL NATIVE STREAM CHECKS PASSED"
