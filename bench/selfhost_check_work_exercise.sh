#!/usr/bin/env bash
# What the typing of a body costs, counted: the allocations `iyi check` makes for one more part of a program that grows. A clock
# on a busy machine tells no work done twice from a slow minute; the count is the same on every run.
#
# 1. The driver (bench/selfhost_check_work_exercise.iyi) builds, with the counters of std/budget.
# 2. A walk's record (SeenIds) holds what it was given. One more read of an instance variable of a generic class, and one more
#    constant, cost what the table below allows, the third sixty of them no more than the second.
#    A program with a channel of a class that has classes below it is typed once.
# 3. The proofs: work that was done for nothing until it was found, done again.
#
#   bench/selfhost_check_work_exercise.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
REPO=$(pwd)
. bench/lib/host.sh || exit 1
require_test_host || exit 1
if [ "$HOST_OS" = darwin ]; then
  export PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:"$PATH"
  export LIBRARY_PATH=${LIBRARY_PATH:-/opt/homebrew/opt/bdw-gc/lib}
fi
export IYI_PATH="$(native_path "$REPO/src")"
unset IYI_WORKERS
export IYI_COMPILER_THREADS=1
WORK=$(mktemp -d "${TMPDIR:-/tmp}/check-work.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
export IYI_CACHE_DIR="$(native_path "$WORK/cache")"
failed=0
fail() { echo "FAIL: $*"; failed=1; }
. bench/lib/bounded_run.sh
. bench/lib/mutation.sh

DRV="$WORK/work$EXE"
build_driver() {
  ./bin/iyi build -Diyi_count_allocs -o "$(native_path "$1")" "$(native_path bench/selfhost_check_work_exercise.iyi)" >"$1.log" 2>&1
}

# The most allocations one more part of a shape may cost: a tenth over what it was when the table was written.
ALLOWED='fields 9
constants 268'

# work_check DRV: 0 when every shape costs no more than it may, 1 when one does or the driver fails.
work_check() {
  local name most second third
  rm -rf "$WORK/shapes"
  mkdir -p "$WORK/shapes"
  bounded_run 300 "$1" "$WORK/run" "$(native_path "$WORK/shapes")"
  case $? in
    0) [ "$(cat "$WORK/run.status")" = 0 ] || { tail -3 "$WORK/run.err"; return 1; } ;;
    1) echo "the driver did not end in 300 s"; return 1 ;;
    *) echo "the driver could not be run"; exit 2 ;;
  esac
  while read -r name most; do
    read -r second third < <(tr -d '\r' <"$WORK/run.out" | sed -n "s/^$name //p")
    [ -n "${third:-}" ] || { echo "$name was not counted"; return 1; }
    if [ "$second" -gt "$most" ] || [ "$third" -gt "$most" ]; then
      echo "$name: one more allocates $second times, later $third times, $most allowed"
      return 1
    fi
    echo "  $name: one more allocates $second times, later $third times, $most allowed"
  done <<<"$ALLOWED"
  third=$(tr -d '\r' <"$WORK/run.out" | sed -n '/^typings of received$/,/^end of received$/p' | grep -c '^Bodies: ')
  [ "$third" -eq 1 ] || { echo "a channel of a class with classes below it: typed $third times, 1 allowed"; return 1; }
  echo "  a channel of a class with classes below it: typed once"
}

echo "== 1. build the driver"
build_driver "$DRV" || { cat "$DRV.log"; echo "SOME CHECK WORK CHECKS FAILED"; exit 1; }

echo "== 2. what one more part costs"
work_check "$DRV" || fail "the typing of a body does more than it did"

echo "== 3. mutation proofs"
MUTANT="$WORK/mutant$EXE"
caught() {
  build_driver "$MUTANT" || { cat "$MUTANT.log"; echo "the mutant does not build"; return 2; }
  work_check "$MUTANT"
}
prove_mutation "an instance variable is looked for in a table of all of them" src/compiler/types/types.iyi \
  '    instance_var_of_table(var_name, InstanceVarWalk.new)' \
  '    all_instance_vars[var_name]?' -- caught || failed=1
prove_mutation "the visitor of an inner body makes tables of its own" src/compiler/semantic/main_visitor.iyi \
  '    inner = MainVisitor.new(@program, @speculation, self)' \
  $'    MainVisitor.new(@program, @speculation)\n    inner = MainVisitor.new(@program, @speculation, self)' -- caught || failed=1
prove_mutation "a local whose address is taken has the program typed again" src/compiler/compiler.iyi \
  '    typed.visitor.settle_addressed' \
  '    nil' -- caught || failed=1
prove_mutation "a walk's record forgets the sixth id" src/compiler/foundation/seen_ids.iyi \
  '    when 5 then @sixth = id' \
  '    when 5 then nil' -- caught || failed=1

if [ "$failed" -ne 0 ]; then
  echo "SOME CHECK WORK CHECKS FAILED"
  exit 1
fi
echo "ALL CHECK WORK CHECKS PASSED"
