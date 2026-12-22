#!/usr/bin/env bash
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
cd "$REPO" || exit 1
REPO_NATIVE="$(native_path "$REPO")"
export IYI_PATH="$REPO_NATIVE/src"
IYI="${IYI_COMPILER:-$REPO/bin/iyi}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")"
. "$REPO/bench/lib/mutation.sh"
invalid_mutant() {
  echo "INVALID MUTANT: $*"
  [ "${_PM_ARMED:-0}" = 1 ]
}
check_cover() {
  rm -f "$WORK/probe$EXE"
  if ! "$IYI" build -o "$WORK_NATIVE/probe$EXE" "$REPO_NATIVE/bench/selfhost_call_cover_probe.iyi" > "$WORK/build.log" 2>&1 ||
     [ ! -x "$WORK/probe$EXE" ]; then
    cat "$WORK/build.log"
    invalid_mutant "cover probe failed to build"
    return $?
  fi
  if ! "$WORK/probe$EXE" > "$WORK/actual"; then
    invalid_mutant "cover probe failed to run"
    return $?
  fi
  printf '%s\n' 'module=A,B' 'trait=A,B' 'virtual=A,B' 'alias-union=A,B' 'two=true' 'two-missing=false' \
    'two-one-arm-wide=true' 'free-second=true' 'wide=true' 'wide-missing=false' 'singles=true' 'singles-missing=false' \
    'no-members=true' 'bit-alias=false' > "$WORK/expected"
  cmp -s "$WORK/actual" "$WORK/expected"
}
check_cover || exit 1
status=0
COVER="$REPO/src/compiler/semantic/cover.iyi"
prove_mutation 'alias cover follows the aliased type' "$COVER" \
  '      append(type.as(AliasType).process_value, result, visited)' '      result << type' -- check_cover || status=1
prove_mutation 'union cover includes each member' "$COVER" \
  '      type.as(UnionType).union_types.each { |member| append(member, result, visited) }' '      result << type' -- check_cover || status=1
prove_mutation 'abstract virtual cover descends into subclasses' "$COVER" \
  '      if base.abstract?' '      if false' -- check_cover || status=1
prove_mutation 'module cover expands its includers' "$COVER" \
  '      type.as(NonGenericModuleType).including_types.each { |member| append(member, result, visited) }' '      result << type' -- check_cover || status=1
prove_mutation 'trait cover expands its implementers' "$COVER" \
  '      type.as(TraitType).including_types.each { |member| append(member, result, visited) }' '      result << type' -- check_cover || status=1
# The combinations of the arguments' members are searched with a set of accepting arms per choice (covered?): a
# combination is covered when some arm accepts every one of its choices. Each rule below is one the answers above read.
prove_mutation 'the search ends covered where it ends on a combination some arm accepts' "$COVER" \
  '    return false if depth == positions.size' '    return true if depth == positions.size' -- check_cover || status=1
prove_mutation 'a combination no arm accepts is not found' "$COVER" \
  '    return true if none' '    return false if none' -- check_cover || status=1
prove_mutation 'an arm accepts no choice of its cover' "$COVER" \
  '        if names[arm].includes?(name)' '        if false && names[arm].includes?(name)' -- check_cover || status=1
prove_mutation 'every arm starts out rejected' "$COVER" \
  '    alive = Array(UInt64).new(words, 0xFFFFFFFFFFFFFFFF_u64)' '    alive = Array(UInt64).new(words, 0_u64)' -- check_cover || status=1
prove_mutation 'an arm past the thirty-second is another arm' "$COVER" \
  '          set[arm >> 6] = set[arm >> 6] | (1_u64 << (arm & 63))' '          set[arm >> 6] = set[arm >> 6] | (1_u64 << (arm & 31))' -- check_cover || status=1
prove_mutation 'a position with no choice leaves a combination uncovered' "$COVER" \
  '    choices.each { |list| return true if list.empty? }' '    choices.each { |list| return false if list.empty? }' -- check_cover || status=1
# The answers are kept by what they read: the arguments' types, and each arm's definition and types (the same
# arguments met by other arms are another answer).
prove_mutation 'an answer is kept by what it reads, not by the number of arguments' "$COVER" \
  '    key = parts.join(",")' '    key = signature.arg_types.size.to_s' -- check_cover || status=1
exit "$status"
