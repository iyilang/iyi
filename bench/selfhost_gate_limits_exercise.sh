#!/usr/bin/env bash
# Proves the time limits of the gates (bench/lib/limits.sh, bench/lib/mutation.sh): no gate may hang silently.
#
#   bash bench/selfhost_gate_limits_exercise.sh
#
# A deliberately looping program stands in for a mutant that makes the compiler loop: a python that starts a python, both
# spinning, each with a marker only this run's command lines hold. With the limits set to a few seconds:
#   1. prove_mutation: the looping check ends with "FAIL: mutation check did not end within N s: <label>", the processes
#      still running are listed with their command lines and CPU seconds, the whole tree is gone (the marker is in no
#      process), the proof is NOT "caught", the mutated source is put back, and the proof after it still runs and is caught.
#   2. gate_run: the looping run ends with status 124 and the FAIL line naming the fixture it was given, its tree gone; a run
#      that ends keeps its status (0, 7), and its output goes where the caller sent it.
#   3. A run that is still running after GATE_HEARTBEAT seconds says so, naming itself.
#   4. bench/selfhost_gates.sh: a gate past SELFHOST_GATE_LIMIT is killed with its tree, fails with status 124 and the log it
#      wrote, says where it is while it is silent, and the gate after it still runs (a copy of the runner with two fake gates).
# Alone these are a few seconds each on Linux and darwin; Windows takes the tree down with taskkill /T.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
. "$REPO/bench/lib/mutation.sh"
status=0
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
MARK="gatelimit_$$_$RANDOM"
export GATE_DIAG_WINDOW=1
PROG="spin$MARK"

# The looping program: a python that starts a python, both spinning. $1 names a fixture, which the command line then holds.
spinner() {
  "$PY" -c "import subprocess, sys
subprocess.Popen([sys.executable, '-c', 'while True: pass  # $MARK'])
while True: pass  # $MARK" "$@"
}
# How many of the spinners are still alive.
survivors() {
  if [ "$HOST_OS" = windows ]; then
    powershell -NoProfile -Command "@(Get-CimInstance Win32_Process | Where-Object { \$_.CommandLine -like '*$MARK*' -and \$_.Name -match 'python' }).Count" | tr -d '\r'
  else
    ps -A -o args= | grep -c "[w]hile True: pass  # $MARK" || true
  fi
}
# expect <what> <text> <file>: the text is in the file.
expect() {
  if grep -Fq -- "$2" "$3"; then
    echo "  ok: $1"
  else
    echo "  FAIL: $1: no \"$2\" in:"
    sed 's/^/    | /' "$3"
    status=1
  fi
}
# expect_not <what> <text> <file>: the text is not in the file.
expect_not() {
  if grep -Fq -- "$2" "$3"; then
    echo "  FAIL: $1: \"$2\" is in:"
    sed 's/^/    | /' "$3"
    status=1
  else
    echo "  ok: $1"
  fi
}
expect_eq() {
  if [ "$2" = "$3" ]; then
    echo "  ok: $1"
  else
    echo "  FAIL: $1: got '$2', want '$3'"
    status=1
  fi
}

echo "== 1. A looping mutation check is ended, named, and the next proof runs"
SRC="$WORK/mutated.txt"
printf 'alpha beta\n' > "$SRC"
cp "$SRC" "$WORK/mutated.orig"
looping_check() { spinner loop_fixture.iyi; }
caught_check() { echo "decisive: the later proof's mutant is seen"; return 1; }
# As in a gate, descriptor 9 is the gate's own output (a file here); no subshell, which would run the WORK trap at its end.
: > "$WORK/mutation.out"
exec 9>> "$WORK/mutation.out"
{
  MUTATION_LIMIT=4 prove_mutation "a looping mutant" "$SRC" alpha gamma -- looping_check
  echo "looping proof status $?"
  prove_mutation "a proof after the looping one" "$SRC" beta delta -- caught_check
  echo "later proof status $?"
} >> "$WORK/mutation.out" 2>&1
exec 9>&-
expect "the looping check is named with its limit" "FAIL: mutation check did not end within 4 s: a looping mutant" "$WORK/mutation.out"
expect "the processes still running are listed with their command lines" "loop_fixture.iyi" "$WORK/mutation.out"
expect "and with their CPU seconds" "still running:" "$WORK/mutation.out"
expect "what they were doing is told before the kill: CPU over the window" "in 1 s) threads=" "$WORK/mutation.out"
expect_not "and of every process, also where ps counts hundredths of a second" "syntax error" "$WORK/mutation.out"
expect "and what the machine had left" "resources: free memory" "$WORK/mutation.out"
expect_not "the looping mutant is not caught" "caught: a looping mutant" "$WORK/mutation.out"
expect "the looping proof is a failure" "looping proof status 1" "$WORK/mutation.out"
expect "the proof after it still runs and is caught" "caught: a proof after the looping one" "$WORK/mutation.out"
expect "and returns 0" "later proof status 0" "$WORK/mutation.out"
expect_eq "no spinner is left running" "$(survivors)" "0"
if cmp -s "$SRC" "$WORK/mutated.orig"; then echo "  ok: the mutated source is put back"; else echo "  FAIL: the mutated source was left changed"; status=1; fi

echo
echo "== 2. A looping run through gate_run is ended with status 124 and named; one that ends keeps its status"
: > "$WORK/run.out"
exec 9>> "$WORK/run.out"
{
  GATE_RUN_LIMIT=4 gate_run spinner looping_fixture.iyi > "$WORK/run.stdout" 2>&1
  echo "looping run status $?"
  gate_run true
  echo "true status $?"
  gate_run bash -c 'echo to the log; exit 7' > "$WORK/exit7.log" 2>&1
  echo "exit 7 status $?"
} >> "$WORK/run.out" 2>&1
exec 9>&-
expect "the looping run is named with the fixture it was given" "FAIL: compiler run did not end within 4 s: spinner looping_fixture.iyi" "$WORK/run.out"
expect "its status is 124" "looping run status 124" "$WORK/run.out"
expect "a run that ends with 0 keeps it" "true status 0" "$WORK/run.out"
expect "a run that ends with 7 keeps it" "exit 7 status 7" "$WORK/run.out"
expect "its output went where the caller sent it" "to the log" "$WORK/exit7.log"
expect_eq "no spinner is left running" "$(survivors)" "0"

echo
echo "== 3. A run still running after the heartbeat says so"
: > "$WORK/beat.out"
exec 9>> "$WORK/beat.out"
{
  GATE_HEARTBEAT=2 gate_run bash -c 'sleep 5' slow_fixture.iyi > /dev/null 2>&1
  echo "slow run status $?"
} >> "$WORK/beat.out" 2>&1
exec 9>&-
expect "the heartbeat names the run" "still running after" "$WORK/beat.out"
expect "and its status is the run's own" "slow run status 0" "$WORK/beat.out"

echo
echo "== 4. A gate past SELFHOST_GATE_LIMIT is killed, named, and the gate after it runs"
RUNNER="$WORK/runner"
mkdir -p "$RUNNER/bench" "$RUNNER/scripts"
cp "$REPO/bench/selfhost_gates.sh" "$REPO/bench/selfhost_gates.weights" "$REPO/bench/selfhost_gates.memory" "$REPO/bench/selfhost_gates.known" "$RUNNER/bench/"
cp -r "$REPO/bench/lib" "$RUNNER/bench/lib"
cat > "$RUNNER/bench/selfhost_fakespin_exercise.sh" <<FAKE
#!/usr/bin/env bash
echo "== 1. a section"
echo "  fixture one_done.iyi"
"$PY" -c "
import subprocess, sys
subprocess.Popen([sys.executable, '-c', 'while True: pass  # $MARK'])
while True: pass  # $MARK"
FAKE
printf '#!/usr/bin/env bash\necho "the gate after it ran"\n' > "$RUNNER/bench/selfhost_faketwo_exercise.sh"
(cd "$RUNNER" && git init -q . && git add -A && git -c user.email=gate@limits -c user.name=gate commit -qm fake) > /dev/null 2>&1 || { echo "  FAIL: no git repository for the runner copy"; status=1; }
# This runner is not the one that runs this gate, so it starts without that one's settings: GitHub's revision check is not
# for a repository with a commit of its own, a second lane needs files this one does not hold (scripts/crystal-upstream.sh),
# and the logs of the two fakes are no part of the shard's.
(cd "$RUNNER" && env -u GITHUB_ACTIONS -u SELFHOST_SOURCE_SHA -u SELFHOST_LANES -u SELFHOST_LANE_ROOT -u SELFHOST_LANE_MEMORY_MB \
  -u SELFHOST_GATE_LOGS -u SELFHOST_GATE_PEAKS -u SELFHOST_JOB_SECONDS \
  SELFHOST_HOST="$HOST_ID" SELFHOST_GATE_LIMIT=6 GATE_HEARTBEAT=2 bash bench/selfhost_gates.sh) > "$WORK/runner.out" 2>&1
expect "the gate past its limit is named" "FAIL: gate did not end within 6 s: selfhost_fakespin_exercise" "$WORK/runner.out"
expect "the gate's last log line says where it was" "fixture one_done.iyi" "$WORK/runner.out"
expect "a silent gate says where it is while it runs" "still running after" "$WORK/runner.out"
expect "its verdict is 124" "selfhost_fakespin_exercise" "$WORK/runner.out"
expect "the log it wrote is printed with the red" "FAIL: gate selfhost_fakespin_exercise did not end within 6 s: killed" "$WORK/runner.out"
expect "the gate after it ran" "the gate after it ran" "$WORK/runner.out"
expect "and the run is red" "failed: selfhost_fakespin_exercise" "$WORK/runner.out"
left="$(survivors)"
expect_eq "no spinner is left running" "$left" "0"
[ "$left" = 0 ] || sed 's/^/    | /' "$WORK/runner.out"

echo
if [ "$status" -eq 0 ]; then
  echo "ALL GATE LIMIT CHECKS PASSED"
else
  echo "SOME GATE LIMIT CHECKS FAILED"
fi
exit "$status"
