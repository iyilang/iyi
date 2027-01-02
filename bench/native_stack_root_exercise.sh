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
# The broken copy is the old line, its local set: unset, it can hold a copy of the register from an earlier call. Only --release saves a register there, and on Windows the native backend pushes above the
# locals as well: the program is run there, and the broken copy cannot be told from the right one.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
. "$REPO/bench/lib/mutation.sh" || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/iyi-stack-root.XXXXXX")" || exit 1
WORK_NATIVE="$(native_path "$WORK")" || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM
IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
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

for mode in "" --release; do
  if ! "$IYI" build $mode -o "$WORK_NATIVE/hosted$EXE" "$fixture" > "$WORK/hosted.log" 2>&1; then
    echo "FAIL: the hosted build ${mode:-default}"; cat "$WORK/hosted.log"; exit 1
  fi
  holds "$WORK/hosted$EXE" "hosted ${mode:-default}" || { echo 'FAIL: a hosted program lost an object'; exit 1; }
  native_holds $mode || { echo 'FAIL: a native program lost an object'; exit 1; }
  echo "  ${mode:-default}: every register's object is there, hosted and native"
done

if [ "$HOST_OS" = windows ]; then
  host_limited 'stack root: the saved registers are above the locals on Windows, so the old line loses nothing there'
  exit 0
fi
native_release_holds() { native_holds --release; }
prove_mutation 'the stopped stack begins at a local' "$REPO/src/iyi/thread.iyi" \
  '      IyiHeap.write64(line + IYI_TL_SP, IyiRoots.stack_pointer)' \
  '      here = 0_u64
      IyiHeap.write64(line + IYI_TL_SP, pointerof(here).address)' -- native_release_holds || exit 1
