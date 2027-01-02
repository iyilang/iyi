#!/usr/bin/env bash
# The register allocator's answer, checked operand by operand (src/compiler/native/alloc_check.iyi).
#
#     bash bench/native_alloc_check_exercise.sh
#
# A native_cg built with -Dcheck_allocation follows every value through the registers and the spill slots of the code allocation
# leaves, and says which operand is read from a register that does not hold its value. It is given native_code_flow.py's random
# functions, as written and optimized, for Linux and Windows x86-64 and macOS arm64, and the back end's own fixtures. Nothing is
# run, so every host checks all three targets: what native_flow finds by a wrong result, this finds where it was made, whether
# or not a run goes there.
#
# What it does not see: what is done to the code after allocation (the peephole, the frame), and whether a value the program
# still needs is where the collector looks (native_stack_root).
set -u
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd -P)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
[ -n "$PY" ] || { echo 'FAIL: a working Python interpreter is required' >&2; exit 1; }
. bench/lib/mutation.sh || exit 1
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_NATIVE_REGALLOC IYI_NATIVE_PEEPHOLE IYI_NATIVE_LIVENESS IYI_NATIVE_MIR_CLEAN IYI_VERIFY_PASSES IYI_TIME_PASSES
IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/native-alloc-check.XXXXXX") || exit 1
WORK_NATIVE=$(native_path "$WORK") || exit 1
trap 'rm -rf "$WORK"' EXIT INT TERM

build_tool() { # build_tool <tool> <name> [flag]
  "$IYI" build ${3:-} -o "$WORK_NATIVE/$2$EXE" "$(native_path "src/compiler/tools/$1.iyi")" > "$WORK/build.log" 2>&1
}
# 1 when an operand is not where its value is, 2 when a tool failed.
allocation_holds() { # allocation_holds <native_cg> <functions> [fixture ...]
  local tool="$1" count="$2"
  shift 2
  "$PY" bench/native_alloc_check.py "$WORK_NATIVE/flow" "$WORK_NATIVE/ir_opt$EXE" "$WORK_NATIVE/$tool$EXE" 0 "$count" --jobs 2 --ir "$@"
}

for tool in "ir_opt ir_opt" "native_cg native_cg -Dcheck_allocation"; do
  build_tool $tool || { cat "$WORK/build.log"; echo "FAIL: ${tool%% *} did not build"; exit 1; }
done
allocation_holds native_cg 1000 bench/fixtures/native_cg/*.ir bench/fixtures/native_regalloc/*.ir || { echo 'FAIL: the allocator reads a register that does not hold the value'; exit 1; }

broken_holds() {
  local rc=0
  build_tool native_cg mutant -Dcheck_allocation || { cat "$WORK/build.log"; return 2; }
  allocation_holds mutant 500 > "$WORK/mutant.log" 2>&1 || rc=$?
  sed -n 1p "$WORK/mutant.log"
  return "$rc"
}
A=src/compiler/native/regalloc_linear.iyi
prove_mutation 'a value in a register a call overwrites is not saved round it' "$A" \
  'if !calls.empty? && calls.last == k # call-saves-of-this-call' 'if false # call-saves-of-this-call' -- broken_holds || exit 1
prove_mutation 'a value a loop keeps in a register is not loaded again after a call' "$A" \
  'next unless @block_at[c] == b && c >= i && member?(instruction(c).clobbers, r) # loop-reload-after-call' 'next # loop-reload-after-call' -- broken_holds || exit 1
prove_mutation 'a spill slot is given on while its value is still read' "$A" \
  'while !alone && ends[ending[done]] > starts[iv] # spill-share-disjoint' \
  'while !alone && done < kept.size - 1 && ending[done] != iv # spill-share-disjoint' -- broken_holds || exit 1
prove_mutation 'a scratch register is taken to hold its value past a call' "$A" \
  'cache[reg] = -1 if reg >= 0 && reg < 64 # call-clobber-invalidates-reload' 'nil # call-clobber-invalidates-reload' -- broken_holds || exit 1
