#!/usr/bin/env bash
# A thread that stops itself for a collection shows it every register its callers hold (#455).
#
#     bash bench/native_stack_root_exercise.sh
#
# bench/fixtures/native_stack_root.iyi puts the only reference to an object into each register a call keeps, stops there and
# looks at the objects after the collection. The native backend lays the registers a function saves below its locals, so the
# collector has to be given the stack pointer: given the address of a local, as it once was, it did not see what
# `IyiThread.stop_here` itself had saved. The hosted compiler saves above the locals and is run for the same answer.
#
# The broken copy is the old line. Only --release saves a register there, and on Windows the native backend pushes above the
# locals as well: the program is run there, and the broken copy cannot be told from the right one.
#
# bench/fixtures/stack_red_zone.iyi is the same for a thread a signal stops, on Linux x86-64: a function without calls that the
# hosted compiler built with --release keeps a value in the 128 bytes under its stack pointer, and the scan begins below them.
# The native backend leaves nothing there. macOS arm64 has such bytes as well, which neither compiler was seen to use.
# Behind the two built cases stand ordinary programs (bench/native_collected_loops.py): loops over buffers that nothing but the
# running function names, beside a thread that collects without a pause. With the old line 15 of 24 went wrong within three
# runs on Linux x86-64, a few of them with an exit status of 0 and a wrong number. That depends on what the runtime keeps in
# a register where it stops: with the collector before #455 none of the 24 did, so a change there can take this proof's power.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
. "$REPO/bench/lib/mutation.sh" || exit 1
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-stack-root.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
export IYI_PATH="$REPO_NATIVE/src"
export IYI_CACHE_DIR="$WORK_NATIVE/cache"
fixture="$REPO_NATIVE/bench/fixtures/native_stack_root.iyi"
expected="every register's object is still there"
case "$HOST_ID" in
  linux-x86_64) TRIPLE=x86_64-unknown-linux-gnu ;;
  darwin-arm64) TRIPLE=aarch64-apple-darwin ;;
  windows-x86_64) TRIPLE=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: no native target for $HOST_ID"; exit 1 ;;
esac

if ! "$IYI" build -o "$WORK_NATIVE/port$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/port.log" 2>&1; then
  echo 'FAIL: the native compiler did not build'; cat "$WORK/port.log"; exit 1
fi

holds() { # holds <executable> <what it is>: 0 when every object is there, 1 when one is gone, 2 for anything else
  local run said
  for run in 1 2 3; do
    said="$("$1" 2>&1 | tr -d '\r')"
    [ "$said" = "$expected" ] && continue
    printf '  %s, run %s: %s\n' "$2" "$run" "$said"
    case "$said" in *'the object is gone'*) return 1 ;; *) return 2 ;; esac
  done
}

native_holds() { # native_holds [--release]
  "$WORK/port$EXE" "$fixture" -o "$WORK_NATIVE/native$EXE" --target "$TRIPLE" --pipeline typed --prelude "$@" > "$WORK/native.log" 2>&1 || {
    cat "$WORK/native.log"
    return 2
  }
  holds "$WORK/native$EXE" "native ${1:-default}"
}

red_zone_holds() { # the hosted --release build: 0 when no buffer is lost, 1 when one is, 2 for anything else
  local said
  if ! "$IYI" build --release -o "$WORK_NATIVE/red$EXE" "$REPO_NATIVE/bench/fixtures/stack_red_zone.iyi" > "$WORK/red.log" 2>&1; then
    cat "$WORK/red.log"
    return 2
  fi
  # A compiler that puts nothing under rsp would pass without the line.
  if ! "$disassembler" -d --no-show-raw-insn "$WORK/red$EXE" | awk '/^[0-9a-f]+ <.*>:$/ { inside = /<\*?leaf</ } inside' |
       grep -Eq 'mov.*, ?-0x[0-9a-f]+\(%rsp\)'; then
    echo '  the leaf keeps nothing under rsp: the program does not ask what it is for'
    return 2
  fi
  said="$("$WORK/red$EXE" 2>&1)"
  [ "$said" = '0 of 200 lost' ] && return 0
  echo "  $said"
  case "$said" in *' of 200 lost') return 1 ;; *) return 2 ;; esac
}

# collected_loops <programs>: 0 when each prints beside the collecting thread what it prints alone, 1 when one does not, 2 for
# anything else.
collected_loops() {
  local seed run
  for seed in $(seq 1 "$1"); do
    "$PY" "$REPO_NATIVE/bench/native_collected_loops.py" "$seed" > "$WORK/loops.iyi" || return 2
    "$WORK/port$EXE" "$WORK_NATIVE/loops.iyi" -o "$WORK_NATIVE/loops$EXE" --target "$TRIPLE" --pipeline typed --prelude --release > "$WORK/loops.log" 2>&1 || {
      cat "$WORK/loops.log"
      return 2
    }
    "$WORK/loops$EXE" alone > "$WORK/alone.out" 2>&1 || { echo "  program $seed fails by itself"; return 2; }
    for run in 1 2 3; do
      "$WORK/loops$EXE" > "$WORK/beside.out" 2>&1 && cmp -s "$WORK/alone.out" "$WORK/beside.out" && continue
      echo "  program $seed, run $run: another answer beside a collecting thread"
      diff "$WORK/alone.out" "$WORK/beside.out" | sed -n 1,3p
      return 1
    done
  done
}

for mode in "" --release; do
  if ! "$IYI" build $mode -o "$WORK_NATIVE/hosted$EXE" "$fixture" > "$WORK/hosted.log" 2>&1; then
    echo "FAIL: the hosted build ${mode:-default}"; cat "$WORK/hosted.log"; exit 1
  fi
  holds "$WORK/hosted$EXE" "hosted ${mode:-default}" || { echo 'FAIL: a hosted program lost an object'; exit 1; }
  native_holds $mode || { echo 'FAIL: a native program lost an object'; exit 1; }
  echo "  ${mode:-default}: every register's object is there, hosted and native"
done

collected_loops 8 || { echo 'FAIL: a program lost an object to a collection'; exit 1; }
echo '  --release: 8 programs of loops answer the same beside a collecting thread'

if [ "$HOST_ID" = linux-x86_64 ]; then
  disassembler=$(command -v "${LLVM_OBJDUMP:-llvm-objdump}" || command -v objdump) || { echo 'FAIL: no llvm-objdump and no objdump'; exit 1; }
  red_zone_holds || { echo 'FAIL: a hosted program stopped by a signal lost a buffer'; exit 1; }
  echo '  hosted --release: a buffer named under the stack pointer alone is there'
  prove_mutation 'the red zone is not scanned' "$REPO/src/iyi/thread.iyi" \
    'sp = IyiHeap.read64(context + IYI_UC_SP) &- 128_u64' 'sp = IyiHeap.read64(context + IYI_UC_SP)' -- red_zone_holds || exit 1
fi
if [ "$HOST_OS" = windows ]; then
  host_limited 'stack root: the saved registers are above the locals on Windows, so the old line loses nothing there'
  exit 0
fi
native_release_holds() { native_holds --release; }
prove_mutation 'the stopped stack begins at a local' "$REPO/src/iyi/thread.iyi" \
  '      IyiHeap.write64(line + IYI_TL_SP, IyiRoots.stack_pointer)' \
  '      here = uninitialized UInt64
      IyiHeap.write64(line + IYI_TL_SP, pointerof(here).address)' -- native_release_holds || exit 1
many_loops() { collected_loops 24; }
prove_mutation 'the same, seen by ordinary programs' "$REPO/src/iyi/thread.iyi" \
  '      IyiHeap.write64(line + IYI_TL_SP, IyiRoots.stack_pointer)' \
  '      here = uninitialized UInt64
      IyiHeap.write64(line + IYI_TL_SP, pointerof(here).address)' -- many_loops || exit 1
