#!/usr/bin/env bash
# Random functions that allocate, through the optimizer and the native back end (bench/native_heap_flow.py): objects put in the
# frame, barriers dropped and joined, references across calls, fibers and threads, against a collector that runs at any call and
# hands out again whatever it did not reach. The answers are those of LLVM's build of the same functions without optimization,
# kept in bench/fixtures/native_flow/heap.txt. The same functions, and those of the native_flow gate, run once more as x86_64
# Windows code, which bench/native_win64_loader.c enters on Linux with that system's convention and checks the registers it keeps.
# On a Mac with arm64 they run as its own code.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
. bench/lib/mutation.sh || exit 1
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_NATIVE_REGALLOC IYI_NATIVE_PEEPHOLE IYI_NATIVE_LIVENESS IYI_NATIVE_MIR_CLEAN IYI_VERIFY_PASSES IYI_TIME_PASSES
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-heap-flow.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
KNOWN="$REPO/bench/fixtures/native_flow"
failed=0
fail() { echo "FAIL: $*"; failed=1; }

build_tool() { ./bin/iyi build -o "$(native_path "$2")" "$(native_path "src/compiler/tools/$1.iyi")" >"$WORK/build.log" 2>&1; }
# heap TARGET OPT CG PASSES, code TARGET OPT CG PASSES
heap() { "$PY" bench/native_code_flow.py "$WORK/heap" "$2" "$3" none 1 "$HEAP_FUNCTIONS" --kind heap --target "$1" --known "$KNOWN/heap.txt" --passes "$4" --jobs 2; }
code() { "$PY" bench/native_code_flow.py "$WORK/code" "$2" "$3" none 1 2001 --target "$1" --known "$KNOWN/known.txt" --passes "$4" --jobs 2; }
HEAP_FUNCTIONS=1201

case "$HOST_OS-$HOST_ARCH" in
  linux-x86_64) TARGETS='linux win64' ;;
  darwin-arm64 | darwin-aarch64) TARGETS=darwin ;;
  *) host_limited 'the machine code is run on x86_64 Linux and on an arm64 Mac'; exit 0 ;;
esac
# The generator is written for Python 3.12.
for candidate in "$PY" python3.12 python3.13 python3.14; do
  "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 12))' 2>/dev/null && { PY=$candidate; break; }
done
"$PY" -c 'import sys; sys.exit(sys.version_info < (3, 12))' || { host_limited 'the generator needs Python 3.12'; exit 0; }

echo '== 1. build iyi-opt and native_cg'
for tool in ir_opt native_cg; do
  build_tool "$tool" "$WORK/$tool$EXE" || { cat "$WORK/build.log"; fail "$tool did not build"; exit 1; }
done

echo '== 2. functions that allocate, and those that do not'
for target in $TARGETS; do
  for passes in release cfg-simplify,mem2reg,simplify,dce,cfg-simplify; do
    heap "$target" "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "$target: a function that allocates differs (passes: $passes)"
    [ "$target" = linux ] || code "$target" "$WORK/ir_opt" "$WORK/native_cg" "$passes" || fail "$target: machine code differs (passes: $passes)"
  done
done

# 1 when the mutant tool changes what a function does, by the named kind on the named target.
changes_a_function() {
  local tool="$1" kind="$2" target="$3" rc=0
  build_tool "$tool" "$WORK/mutant$EXE" || { cat "$WORK/build.log"; return 2; }
  if [ "$tool" = ir_opt ]; then
    "$kind" "$target" "$WORK/mutant" "$WORK/native_cg" release >"$WORK/mutant.log" 2>&1 || rc=$?
  else
    "$kind" "$target" "$WORK/ir_opt" "$WORK/mutant" release >"$WORK/mutant.log" 2>&1 || rc=$?
  fi
  tail -n 2 "$WORK/mutant.log" | cut -c1-300
  [ "$rc" -ne 1 ] || grep -Eq '^seed [0-9]+: ' "$WORK/mutant.log" || return 2
  return "$rc"
}

echo '== 3. mutation proofs'
HERE=${TARGETS%% *}
if [ "$HERE" = linux ]; then
  prove_mutation 'escape: an object stored where others see it stays in the frame' src/compiler/ir/opt/escape.iyi \
    '            safe = false # mutation S9-store: change false to true' \
    '            safe = true # mutation S9-store: change false to true' \
    -- changes_a_function ir_opt heap linux || fail 'a stored object in the frame is not seen'
  prove_mutation 'escape: an object given to a function stays in the frame' src/compiler/ir/opt/escape.iyi \
    'argument_attributes_safe?(inst, index, candidate, offsets) # mutation S9-call: change to true' \
    'argument_attributes_safe?(inst, index, candidate, offsets) || true # mutation S9-call: change to true' \
    -- changes_a_function ir_opt heap linux || fail 'a kept object in the frame is not seen'
  prove_mutation 'escape: a round of a loop writes over the object of the round before' src/compiler/ir/opt/escape.iyi \
    '              safe = false if cyclic_phi[inst] # mutation S9-loop: change false to true' \
    '              safe = true if cyclic_phi[inst] # mutation S9-loop: change false to true' \
    -- changes_a_function ir_opt heap linux || fail 'two objects in one frame slot are not seen'
  prove_mutation 'barrier: a stored reference is taken for a constant' src/compiler/ir/opt/barrier.iyi \
    '        return false unless constant_nonpointer?(store.args[0]) # mutation S9B1: only pointer-free stored values' \
    '        nil # mutation S9B1: only pointer-free stored values' \
    -- changes_a_function ir_opt heap linux || fail 'a dropped barrier is not seen'
  prove_mutation 'Win64: a register the convention keeps is written and not saved' src/compiler/native/amd64/win64.iyi \
    '    f.callee_saved << reg if written.includes?(reg) && !f.callee_saved.includes?(reg) # win64-written-saved' \
    '    nil # win64-written-saved' \
    -- changes_a_function native_cg code win64 || fail 'a changed register of the caller is not seen'
else
  prove_mutation 'arm64: a register the convention keeps is written and not saved' src/compiler/native/frame.iyi \
    '    f.callee_saved << reg if written.includes?(reg) && !f.callee_saved.includes?(reg) # save-written-callee-saved' \
    '    nil # save-written-callee-saved' \
    -- changes_a_function native_cg code darwin || fail 'a changed register of the caller is not seen'
fi

echo
if [ "$failed" -eq 0 ]; then
  echo 'ALL NATIVE HEAP FLOW CHECKS PASSED!'
  exit 0
fi
echo 'SOME NATIVE HEAP FLOW CHECKS FAILED'
exit 1
