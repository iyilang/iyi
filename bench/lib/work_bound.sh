#!/usr/bin/env bash
# Runs a program under a bound on the work it does, told as times what another run cost on the same machine a moment before
# (bench/lib/work.py says how work is counted, and why not in seconds).
#
#   . "$REPO/bench/lib/work_bound.sh"         # after $PY, a working Python 3, is known
#   cost="$(work_cost RUNS EXE [ARG...])"     # the least of RUNS runs; fails when one does not exit 0
#   work_bounded TIMES COST PREFIX EXE [ARG...]
#
# work_bounded is bench/lib/bounded_run.sh's bounded_run with a bound of TIMES x COST: stdin from /dev/null, stdout to
# PREFIX.out, stderr to PREFIX.err, the exit status to PREFIX.status. Returns
#   0  the program ended on its own within the bound, whatever its status;
#   1  it did more work than the bound, and was ended if it had not ended;
#   2  it could not be started, or stood still.
# WORK_TIMES then says how much it did, in tenths of COST ("3.4"), for the gate's log.
#
#   work_lines FILE     # writes a program of 4,000 assignments
#
# The program to hold a compiler's work on a small fixture to. One line would not do: what starting the process costs is most
# of it then, and that is another part of the whole in instructions than in time.

# A path as python takes it: a Windows one does not know the shell's own.
_work_path() { if command -v cygpath > /dev/null 2>&1; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
_WORK_PY="$(_work_path "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/work.py")"

work_cost() {
  local runs="$1" exe cost
  exe="$(_work_path "$2")"
  shift 2
  cost="$("$PY" "$_WORK_PY" cost "$runs" "$exe" "$@")" || return 2
  printf '%s\n' "${cost%$'\r'}"
}

work_bounded() {
  local times="$1" cost="$2" prefix="$3" exe rc=0 work
  exe="$(_work_path "$4")"
  shift 4
  WORK_TIMES="?"
  "$PY" "$_WORK_PY" bounded "$((times * cost))" "$(_work_path "$prefix")" "$exe" "$@" || rc=$?
  [ "$rc" -le 1 ] || return 2
  work="$(tr -d '\r\n' < "$prefix.work")"
  WORK_TIMES="$((work / cost)).$((work * 10 / cost % 10))"
  return "$rc"
}

work_lines() { awk 'BEGIN { for (i = 0; i < 4000; i++) print "v" i " = " i }' > "$1"; }
