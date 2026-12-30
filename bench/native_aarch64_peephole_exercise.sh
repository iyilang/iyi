#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
REPO=$(pwd)
export IYI_PATH="$REPO/src"
IYI=${IYI_TEST_COMPILER:-"$REPO/.build/iyi"}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/aarch64-peephole.XXXXXX") || exit 2
trap 'rm -rf "$WORK"' EXIT
. bench/lib/mutation.sh

build_fixture() {
  "$IYI" build -o "$WORK/test" bench/fixtures/native_aarch64_peephole.iyi >"$WORK/build.log" 2>&1 || { cat "$WORK/build.log"; return 2; }
}
check_mutant() {
  build_fixture || return 2
  "$WORK/test" >"$WORK/result.log" 2>&1
  rc=$?
  [ "$rc" -ne 0 ] || return 2
  if grep -Fq "$EXPECTED" "$WORK/result.log"; then return 1; fi
  cat "$WORK/result.log"
  return 2
}
mutation() {
  EXPECTED=$2
  export EXPECTED
  prove_mutation "$1" "$3" "$4" "$5" -- check_mutant
}

build_fixture || exit 2
"$WORK/test" || exit 1
file=src/compiler/native/aarch64/peephole.iyi
mutation 'flag branch condition' 'condition branch' "$file" 'following.cond = following.opcode == MOp::Cbz.value.to_i32 ? inst.cond ^ 1 : inst.cond' 'following.cond = inst.cond' || exit 1
mutation 'bit branch index' 'bit branch' "$file" 'branch.imm = inst.imm' 'branch.imm = 0_i64' || exit 1
mutation 'symbol field offset' 'address offset' "$file" 'inst.imm = inst.imm + offset' 'inst.imm = 0_i64' || exit 1
mutation 'symbol offset sign' 'address offset subtract' "$file" 'offset = following.opcode == MOp::SubImm.value.to_i32 ? -following.imm : following.imm' 'offset = following.imm' || exit 1
mutation 'multiply identity' 'multiply identity' "$file" 'left == 1_i64 || right == 1_i64' 'left == 2_i64 || right == 2_i64' || exit 1
mutation 'low word store' 'low-word store' "$file" 'following.size <= 32' 'following.size < 32' || exit 1
encoder=src/compiler/native/aarch64/encode.iyi
mutation 'page relocation addend' 'page relocation addend' "$encoder" 'reloc(RelocKind::A64AdrpPage21, inst.sym, inst.imm)' 'reloc(RelocKind::A64AdrpPage21, inst.sym)' || exit 1
mutation 'offset relocation addend' 'offset relocation addend' "$encoder" 'reloc(RelocKind::A64AddLo12, inst.sym, inst.imm)' 'reloc(RelocKind::A64AddLo12, inst.sym)' || exit 1

# narrow.iyi drops the 32-bit extensions nothing reads past bit 31: on hand-written MIR here, and below, on darwin
# arm64, on a program of negative values read through 64 bits.
narrow=src/compiler/native/aarch64/narrow.iyi
build_narrow() {
  "$IYI" build -o "$WORK/narrow" bench/fixtures/native_aarch64_narrow.iyi >"$WORK/narrow-build.log" 2>&1 || { cat "$WORK/narrow-build.log"; return 2; }
}
check_narrow_mutant() {
  build_narrow || return 2
  "$WORK/narrow" >"$WORK/narrow.log" 2>&1
  rc=$?
  [ "$rc" -ne 0 ] || return 2
  if grep -Fq "$EXPECTED" "$WORK/narrow.log"; then return 1; fi
  cat "$WORK/narrow.log"
  return 2
}
narrow_mutation() {
  EXPECTED=$2
  export EXPECTED
  prove_mutation "$1" "$narrow" "$3" "$4" -- check_narrow_mutant
}
build_narrow || exit 2
"$WORK/narrow" || exit 1
narrow_mutation 'a 64-bit store reads low' 'doubleword store' 'input == 0 && !inst.fp && inst.size <= 32 # narrow-stored-value' 'input == 0 && !inst.fp' || exit 1
narrow_mutation 'an argument register reads low' 'argument register read whole' '!whole[inst.defs[0].reg] : inst.low_half # narrow-copy' '!whole[inst.defs[0].reg] : true' || exit 1
narrow_mutation 'a widened result reads low' 'widened sum' 'unread_above?(inst, whole) # narrow-result' 'true' || exit 1
narrow_mutation 'every compare is 32-bit' 'compare with a product' 'extended_inputs?(inst, extended) # narrow-compare' 'true' || exit 1

if [ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ]; then
  runtime=bench/fixtures/native_aarch64_peephole_runtime.ir
  sed '/^module /d' "$runtime" | cc -O0 -Wno-override-module -x ir - -o "$WORK/hosted" >"$WORK/hosted-build.log" 2>&1 || { cat "$WORK/hosted-build.log"; exit 2; }
  "$WORK/hosted" >"$WORK/expected" || exit 2
  build_runtime_driver() {
    "$REPO/bin/iyi" build -o "$WORK/native-cg" src/compiler/tools/native_cg.iyi >"$WORK/driver-build.log" 2>&1 || { cat "$WORK/driver-build.log"; return 2; }
  }
  run_runtime() {
    "$WORK/native-cg" obj "$runtime" "$WORK/runtime.o" >"$WORK/object.log" 2>&1 || { cat "$WORK/object.log"; return 2; }
    cc "$WORK/runtime.o" bench/fixtures/native_cg/rt_stub.c -o "$WORK/runtime" >"$WORK/link.log" 2>&1 || { cat "$WORK/link.log"; return 2; }
    "$WORK/runtime" >"$WORK/runtime-result" 2>&1 || return 2
    cmp -s "$WORK/expected" "$WORK/runtime-result"
  }
  build_runtime_driver || exit 2
  run_runtime || { echo 'runtime parity failed'; exit 1; }
  "$WORK/native-cg" mir "$runtime" multiply >"$WORK/multiply.mir" || exit 2
  "$WORK/native-cg" mir "$runtime" addr_return >"$WORK/address.mir" || exit 2
  if grep -q 'Mul/64' "$WORK/multiply.mir"; then echo 'multiply identity did not fire'; exit 1; fi
  grep -q 'AddrSym/64.*#imm=16' "$WORK/address.mir" || { echo 'symbol offset did not fire'; exit 1; }
  check_runtime_mutant() {
    build_runtime_driver || return 2
    run_runtime
    rc=$?
    [ "$rc" -eq 1 ] && return 1
    return 2
  }
  prove_mutation 'multiply identity changes runtime result' "$file" \
    'other = left == 1_i64 ? inst.uses[1] : inst.uses[0]' \
    'other = left == 1_i64 ? inst.uses[0] : inst.uses[1]' -- check_runtime_mutant || exit 1
  prove_mutation 'symbol offset changes runtime result' "$file" \
    'inst.imm = inst.imm + offset' \
    'inst.imm = 0_i64' -- check_runtime_mutant || exit 1

  synthetic=bench/fixtures/native_aarch64_peephole_synthetic.iyi
  harness=bench/fixtures/native_aarch64_peephole_runtime.c
  cc -DREFERENCE "$harness" -o "$WORK/reference" || exit 2
  "$WORK/reference" >"$WORK/synthetic-expected" || exit 2
  build_synthetic() {
    "$IYI" build -o "$WORK/synthetic" "$synthetic" >"$WORK/synthetic-build.log" 2>&1 || { cat "$WORK/synthetic-build.log"; return 2; }
    "$WORK/synthetic" >"$WORK/synthetic.s" || return 2
    cc "$WORK/synthetic.s" "$harness" -o "$WORK/synthetic-run" >"$WORK/synthetic-link.log" 2>&1 || { cat "$WORK/synthetic-link.log"; return 2; }
    "$WORK/synthetic-run" >"$WORK/synthetic-result" 2>&1 || return 2
    cmp -s "$WORK/synthetic-expected" "$WORK/synthetic-result"
  }
  build_synthetic || { echo 'synthetic MIR runtime parity failed'; exit 1; }
  check_synthetic_mutant() {
    build_synthetic
    rc=$?
    [ "$rc" -eq 1 ] && return 1
    return 2
  }
  prove_mutation 'bit branch changes runtime result' "$file" \
    'branch.imm = inst.imm' 'branch.imm = 0_i64' -- check_synthetic_mutant || exit 1
  prove_mutation 'flag branch changes runtime result' "$file" \
    'branch.cond = branch.opcode == MOp::Cbz.value.to_i32 ? inst.cond ^ 1 : inst.cond' \
    'branch.cond = inst.cond' -- check_synthetic_mutant || exit 1
  prove_mutation 'shifted bit branch changes runtime result' "$file" \
    'following.imm = following.imm + inst.imm' 'following.imm = 0_i64' -- check_synthetic_mutant || exit 1
  prove_mutation 'copy compaction changes runtime result' "$file" \
    'inst.defs[0] = following.defs[0]' \
    'inst.defs[0] = inst.defs[0]' -- check_synthetic_mutant || exit 1
  prove_mutation 'low-word store changes runtime result' "$file" \
    $'\n          following.uses[0] = inst.uses[0]\n          result << following' \
    $'\n          following.uses[0] = following.uses[1]\n          result << following' -- check_synthetic_mutant || exit 1

  # The native back end at --release, whichever compiler $IYI is: negative values read through 64 bits, and a 32-bit
  # product that overflows.
  "$IYI" build -o "$WORK/compile-native" src/compiler/tools/compile_native.iyi >"$WORK/tool-build.log" 2>&1 || { cat "$WORK/tool-build.log"; exit 2; }
  "$WORK/compile-native" bench/fixtures/native_aarch64_narrow_run.iyi -o "$WORK/narrow-run" --pipeline typed --prelude --release >"$WORK/narrow-run-build.log" 2>&1 || { cat "$WORK/narrow-run-build.log"; exit 2; }
  "$WORK/narrow-run" >"$WORK/narrow-run.out" 2>&1 || { cat "$WORK/narrow-run.out"; exit 1; }
  printf '%s\n' -13 -5 -8 -15 -6 -5 true true true -6 -12 | diff - "$WORK/narrow-run.out" || { echo 'a 32-bit value read through 64 bits is wrong'; exit 1; }
  if "$WORK/narrow-run" overflow >"$WORK/narrow-overflow.out" 2>&1; then echo '32-bit multiply overflow was not caught'; exit 1; fi
  grep -qi 'overflow' "$WORK/narrow-overflow.out" || { cat "$WORK/narrow-overflow.out"; exit 1; }
  echo '    negative 32-bit values read through 64 bits, and multiply overflow: as expected'
fi
