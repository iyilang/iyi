#!/usr/bin/env bash
# The chaos scheduler in programs the self-hosted compiler builds (`iyi test --chaos`, SPEC.md III.4.17).
#
#   bash bench/selfhost_chaos_exercise.sh
#
#   1. The compiler, built here, builds bench/fixtures/chaos_first_steps.iyi with -Diyi_chaos. Each seed's run prints what the
#      hosted compiler's program prints, the points passed and the schedule's hash among it, and --release runs too.
#   2. A switch this compiler does not do is refused by name, never ignored.
#   3. bench/chaos_exercise.sh, whole, with this compiler: its seeds, its schedules and its broken copies of the scheduler.
#   4. Broken copies of the compiler: a chaos point left in the runtime's atomics, the program's own loops unchecked, and the
#      program's flags not read.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
HOSTED="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
REPO_NATIVE="$(native_path "$REPO")" || exit 1
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
WORK_NATIVE="$(native_path "$WORK")" || exit 1
. "$REPO/bench/lib/mutation.sh"
export IYI_PATH="$REPO_NATIVE/src"
PREEMPT="$REPO/src/compiler/lower/preempt.iyi"
FIXTURE="$REPO_NATIVE/bench/fixtures/chaos_first_steps.iyi"

build_port() { # name
  "$HOSTED" build -o "$WORK_NATIVE/$1$EXE" "$REPO_NATIVE/src/compiler/stage1.iyi" > "$WORK/$1.log" 2>&1 || {
    echo "  $1 did not build:"; tail -20 "$WORK/$1.log"; return 2
  }
}

# Seeds 1 to 3 on one worker, where a seed names one schedule: the program's lines with the trace, as one file.
traces() { # program, output
  local seed code
  : > "$2"
  for seed in 1 2 3; do
    IYI_CHAOS="$seed" IYI_CHAOS_TRACE=1 IYI_WORKERS=1 timeout -k 5 120 "$1" > "$2.one" 2>&1
    code=$?
    { echo "seed $seed exit $code"; tr -d '\r' < "$2.one"; } >> "$2"
  done
}

same_steps() { # compiler
  local seed workers
  rm -f "$WORK/steps$EXE" "$WORK/steps-release$EXE"
  "$1" build --no-color -Diyi_chaos -o "$WORK_NATIVE/steps$EXE" "$FIXTURE" > "$WORK/steps.log" 2>&1 || { echo "  the chaos build failed:"; tail -5 "$WORK/steps.log"; return 1; }
  traces "$WORK/steps$EXE" "$WORK/steps.out"
  cmp -s "$WORK/hosted.out" "$WORK/steps.out" || { echo "  the runs differ from the hosted program's:"; diff "$WORK/hosted.out" "$WORK/steps.out" | grep '^>' | head -6; return 1; }
  "$1" build --no-color -Diyi_chaos --release -o "$WORK_NATIVE/steps-release$EXE" "$FIXTURE" > "$WORK/steps.log" 2>&1 || { echo "  the --release chaos build failed:"; tail -5 "$WORK/steps.log"; return 1; }
  for seed in 1 2 3; do
    for workers in 1 4; do
      IYI_CHAOS="$seed" IYI_WORKERS="$workers" timeout -k 5 120 "$WORK/steps-release$EXE" > "$WORK/release.out" 2>&1 && [ "$(tr -d '\r' < "$WORK/release.out")" = "turns 1" ] || {
        echo "  --release, seed $seed on $workers workers:"; head -3 "$WORK/release.out"; return 1
      }
    done
  done
}

echo "== 1. A chaos program takes the hosted compiler's schedule"
build_port port || exit 1
"$HOSTED" build -Diyi_chaos -o "$WORK_NATIVE/hosted$EXE" "$FIXTURE" > "$WORK/hosted.log" 2>&1 || { echo "FAIL: the hosted chaos build"; tail -20 "$WORK/hosted.log"; exit 1; }
traces "$WORK/hosted$EXE" "$WORK/hosted.out"
[ "$(grep -c '^turns 1$' "$WORK/hosted.out")" -eq 3 ] || { echo "FAIL: the hosted program did not end as it should:"; cat "$WORK/hosted.out"; exit 1; }
same_steps "$WORK/port$EXE" || { echo "FAIL: the chaos program"; exit 1; }
sed 's/^/  /' "$WORK/steps.out"

echo "== 2. A switch this compiler has not is refused by name"
echo 'puts "built"' > "$WORK/switch.iyi"
switches=(no_number_autocast preview_overload_order)
[ "$HOST_ID" = windows-x86_64 ] && switches+=(preempt_check_accessor)
for switch in "${switches[@]}"; do
  "$WORK/port$EXE" build --no-color "-D$switch" -o "$WORK_NATIVE/switch$EXE" "$WORK_NATIVE/switch.iyi" > "$WORK/switch.log" 2>&1
  code=$?
  if [ "$code" -eq 0 ] || ! grep -qF -- "-D$switch" "$WORK/switch.log" || ! grep -qF 'in 0.23.0' "$WORK/switch.log"; then
    echo "FAIL: -D$switch (exit $code): $(head -3 "$WORK/switch.log")"; exit 1
  fi
  echo "  $(grep -m1 -F -- "-D$switch" "$WORK/switch.log" | cut -c1-110)"
done

echo "== 3. bench/chaos_exercise.sh with this compiler"
IYI="$WORK_NATIVE/port$EXE" CHAOS_NAMES=program bash "$REPO/bench/chaos_exercise.sh" || { echo "FAIL: bench/chaos_exercise.sh"; exit 1; }

echo "== 4. Broken copies of the compiler"
status=0
copy_differs() { # words of the difference
  build_port mutant || return 2
  same_steps "$WORK/mutant$EXE" > "$WORK/mutant.txt"
  case $? in
    0) return 0 ;;
    *) grep -qE "$1" "$WORK/mutant.txt" || { echo "  another failure than \"$1\":"; cat "$WORK/mutant.txt"; return 2; }; return 1 ;;
  esac
}
prove_mutation "a chaos point stays in the runtime's atomics" "$PREEMPT" \
  'return false unless d.name == "at_atomic" && chaos?(low)' 'return false' -- copy_differs 'stack overflow' || status=1
prove_mutation "the program's own loops are not checked under chaos" "$REPO/src/compiler/lower/lower.iyi" \
  'low.current_context.iyi_preempt = chaos?(low) && preempt_on?(low)' 'low.current_context.iyi_preempt = false' -- copy_differs 'schedule' || status=1
prove_mutation "a flag of the build is not the program's" "$REPO/src/compiler/semantic/normalizer.iyi" \
  'if (built_with = @macro_flags) && built_with.any? { |flag| flag == name }' 'if (built_with = @macro_flags) && built_with.any? { |flag| flag == name && false }' -- copy_differs 'stack overflow' || status=1
if [ "$status" -ne 0 ]; then echo "FAIL: a proof"; exit 1; fi
echo "== the chaos scheduler, built by this compiler: every check held"
