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
mutation 'flag branch condition' 'condition branch' "$file" 'inst.cond ^ 1' 'inst.cond' || exit 1
mutation 'bit branch index' 'bit branch' "$file" 'branch.imm = inst.imm' 'branch.imm = 0_i64' || exit 1
mutation 'symbol field offset' 'address offset' "$file" 'inst.imm = inst.imm + offset' 'inst.imm = 0_i64' || exit 1
mutation 'constant reuse' 'constant reuse' "$file" 'constants[inst.imm]?' 'constants[0_i64]?' || exit 1
mutation 'multiply identity' 'multiply identity' "$file" 'left == 1_i64 || right == 1_i64' 'left == 2_i64 || right == 2_i64' || exit 1
mutation 'low word store' 'low-word store' "$file" 'following.size <= 32' 'following.size < 32' || exit 1
encoder=src/compiler/native/aarch64/encode.iyi
mutation 'page relocation addend' 'page relocation addend' "$encoder" 'reloc(RelocKind::A64AdrpPage21, inst.sym, inst.imm)' 'reloc(RelocKind::A64AdrpPage21, inst.sym)' || exit 1
mutation 'offset relocation addend' 'offset relocation addend' "$encoder" 'reloc(RelocKind::A64AddLo12, inst.sym, inst.imm)' 'reloc(RelocKind::A64AddLo12, inst.sym)' || exit 1
