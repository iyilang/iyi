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
#
# bench/fixtures/stack_red_zone.iyi is the same for a thread a signal stops, on Linux x86-64: a function without calls that the
# hosted compiler built with --release keeps a value in the 128 bytes under its stack pointer, and the scan begins below them.
# The native backend leaves nothing there. macOS arm64 has such bytes as well, which neither compiler was seen to use.
#
# The other way round, a register must not hold what is no longer wanted: bench/fixtures/dead_register.iyi reads trees for the
# last time and collects. The native backend empties a callee-saved register where the value in it dies
# (compiler/native/dead_registers.iyi); the broken copy does not, and neither does one that takes no register to hold an
# address, since x86_64 empties those alone. The program is built by the native compiler alone: the hosted
# compiler keeps one of the trees.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)" || exit 1
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
. "$REPO/bench/lib/mutation.sh" || exit 1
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

for mode in "" --release; do
  if ! "$IYI" build $mode -o "$WORK_NATIVE/hosted$EXE" "$fixture" > "$WORK/hosted.log" 2>&1; then
    echo "FAIL: the hosted build ${mode:-default}"; cat "$WORK/hosted.log"; exit 1
  fi
  holds "$WORK/hosted$EXE" "hosted ${mode:-default}" || { echo 'FAIL: a hosted program lost an object'; exit 1; }
  native_holds $mode || { echo 'FAIL: a native program lost an object'; exit 1; }
  echo "  ${mode:-default}: every register's object is there, hosted and native"
done

dead_free() { # dead_free <the native compiler>: 0 when the dead trees are free, 1 when one is marked, 2 for anything else
  local said
  if ! "$1" "$REPO_NATIVE/bench/fixtures/dead_register.iyi" -o "$WORK_NATIVE/dead$EXE" --target "$TRIPLE" --pipeline typed --prelude --release > "$WORK/dead.log" 2>&1; then
    cat "$WORK/dead.log"
    return 2
  fi
  said="$("$WORK/dead$EXE" 2>&1 | tr -d '\r')"
  [ "$said" = 'in a row: the dead trees are free
in a loop: the dead trees are free' ] && return 0
  printf '%s\n' "$said"
  case "$said" in *'a dead tree was marked'*) return 1 ;; *) return 2 ;; esac
}
dead_free_rebuilt() { # the same with a native compiler built from the sources as they are
  if ! "$IYI" build -o "$WORK_NATIVE/rebuilt$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/rebuilt.log" 2>&1; then
    cat "$WORK/rebuilt.log"
    return 2
  fi
  dead_free "$WORK/rebuilt$EXE"
}
dead_free "$WORK/port$EXE" || { echo 'FAIL: a native program marked a dead tree'; exit 1; }
echo '  --release: a tree nothing reads again is not marked'
prove_mutation 'a dead register keeps its value' "$REPO/src/compiler/native/driver.iyi" \
  '  empty_dead_registers(mf, roots)
' '' -- dead_free_rebuilt || exit 1
case "$HOST_ID" in *x86_64) # on arm64 every register is taken to hold one
  prove_mutation 'no register is taken to hold an address' "$REPO/src/compiler/native/dead_registers.iyi" \
    '(v >= roots.values.size || roots.values[v]) # home-of-an-address' 'v >= roots.values.size # home-of-an-address' \
    -- dead_free_rebuilt || exit 1 ;;
esac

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
  '      here = 0_u64
      IyiHeap.write64(line + IYI_TL_SP, pointerof(here).address)' -- native_release_holds || exit 1
