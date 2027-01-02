#!/usr/bin/env bash
# Runs a program under a time bound, for the gates that execute what they build.
#
#   . "$REPO/bench/lib/bounded_run.sh"
#   bounded_run SECONDS EXE PREFIX [ARG...]
#
# EXE runs with ARG... (none when omitted) and stdin from /dev/null. Its stdout goes to
# PREFIX.out, its stderr to PREFIX.err, and its exit status to PREFIX.status
# (128 + N when signal N ended it). Returns
#   0  the program ended on its own, whatever its status;
#   1  the bound ended it: PREFIX.timeout exists;
#   2  it could not be started, or its end could not be observed.
#
# The bound is Perl's alarm, set in the child before exec, so SIGALRM ends the
# program itself after SECONDS. Perl is on every host the gates run on; GNU
# timeout is not on macOS. An alarm is told apart from a program that exits
# 142 by the signal in its wait status. On Windows an alarm, like any signal of
# Git bash's to a native program, ends more than that program (end_process.sh),
# so the bound is watched by this shell, which ends the program by its own pid.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/end_process.sh" || exit 1

bounded_run() {
  local seconds=$1 exe=$2 prefix=$3 status
  shift 3
  rm -f "$prefix.timeout" "$prefix.exec-error" "$prefix.done" || return 2
  if [ "$END_PROCESS_WINDOWS" = yes ]; then
    _bounded_run_watched "$seconds" "$exe" "$prefix" "$@"
  else
    _bounded_run_alarm "$seconds" "$exe" "$prefix" "$@"
  fi
  status=$?
  echo "$status" >"$prefix.status" || return 2
  [ -e "$prefix.done" ] && [ ! -e "$prefix.exec-error" ] || return 2
  [ ! -e "$prefix.timeout" ] || return 1
  return 0
}

_bounded_run_alarm() {
  local seconds=$1 exe=$2 prefix=$3
  shift 3
  perl -e '
    my ($seconds, $timeout, $error, $done, $exe, @args) = @ARGV;
    my $pid = fork();
    defined($pid) or die "fork: $!";
    if ($pid == 0) {
      alarm $seconds;
      exec { $exe } $exe, @args;
      open my $fh, ">", $error or die "exec and error marker failed: $!";
      print $fh "exec failed: $!\n";
      close $fh or die "error marker: $!";
      exit 127;
    }
    my $waited = waitpid($pid, 0);
    my $status = $?;
    $waited == $pid or die "waitpid: $!";
    if (($status & 127) == 14) {
      open my $fh, ">", $timeout or die "timeout marker: $!";
      close $fh or die "timeout marker: $!";
    }
    open my $fh, ">", $done or die "completion marker: $!";
    close $fh or die "completion marker: $!";
    exit (($status & 127) ? 128 + ($status & 127) : $status >> 8);
  ' "$seconds" "$prefix.timeout" "$prefix.exec-error" "$prefix.done" "$exe" "$@" </dev/null >"$prefix.out" 2>"$prefix.err"
}

_bounded_run_watched() {
  local seconds=$1 exe=$2 prefix=$3 pid status deadline
  shift 3
  command -v "$exe" >/dev/null || return 127
  "$exe" "$@" </dev/null >"$prefix.out" 2>"$prefix.err" &
  pid=$!
  deadline=$((SECONDS + seconds))
  while kill -0 "$pid" 2>/dev/null; do
    # An end that fails is of a program that has just ended: the next look says so.
    if [ "$SECONDS" -ge "$deadline" ] && end_process "$pid" KILL; then
      : >"$prefix.timeout"
      break
    fi
    sleep 0.1
  done
  wait "$pid"
  status=$?
  : >"$prefix.done"
  return "$status"
}
