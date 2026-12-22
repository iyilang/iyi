#!/usr/bin/env bash
# Time limits for the selfhost gates: no gate may hang silently.
#
#   . "$REPO/bench/lib/limits.sh"            (bench/lib/mutation.sh sources it)
#   gate_run <command...>                    runs <command> under a deadline
#
# A compiler run in a gate (the port's tool, a mutant of it, the hosted compiler) has no time of its own: a mutant that
# makes the typer loop runs at 100% CPU until the CI job's limit, or for a day on a box nobody watches (a seminl mutant on
# tev ran for 20 hours). So every such run is made through gate_run, and every mutation check through prove_mutation
# (bench/lib/mutation.sh), which wait with this file's _gl_wait:
#
#   - GATE_RUN_LIMIT seconds (default 1800) for gate_run, MUTATION_LIMIT seconds (default 1800) for a mutation check. Past
#     it the command's whole process tree is killed (a process group and its descendants on Linux and macOS; `taskkill /T /F`
#     of the Windows pid on MSYS, where killing the shell leaves the native programs it started running), the line
#     `FAIL: <what> did not end within N s: <label>` is printed with the command line and CPU seconds of each process still
#     running, and the gate goes on. The run counts as a failure, never as a caught mutation: gate_run returns 124, and
#     prove_mutation returns 1 without "caught".
#   - GATE_HEARTBEAT seconds (default 300): a command still running after that long says so, naming its label and the
#     processes it is running, every time again, so a CI log shows where a quiet gate is.
#
# The FAIL and heartbeat lines go to the descriptor 9 a gate keeps for its own output (`exec 9>&1`) when it is open, to
# standard error otherwise: a run's own output is redirected to a log, and these lines are for the gate's reader.

case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) _GL_WIN=1 ;;
  *) _GL_WIN=0 ;;
esac
_GL_TIMED_OUT=0

# _gl_say <text>: a line for the gate's reader.
_gl_say() {
  if { : >&9; } 2>/dev/null; then
    printf '%s\n' "$*" >&9
  else
    printf '%s\n' "$*" >&2
  fi
}

# _gl_winpid <pid>: the Windows pid of an MSYS pid (the pid itself elsewhere); nothing when it has none.
_gl_winpid() {
  if [ "$_GL_WIN" -eq 1 ]; then
    local win
    win="$(ps -p "$1" 2>/dev/null | awk 'NR == 2 { print $4 }')"
    [ -z "$win" ] || printf '%s\n' "$win"
  else
    printf '%s\n' "$1"
  fi
}

# _gl_descendants <pid>: <pid> and every process below it, one per line (not on MSYS, where the tree is the Windows one).
_gl_descendants() {
  ps -A -o pid= -o ppid= 2>/dev/null | awk -v root="$1" '
    { p[NR] = $1; q[NR] = $2; n = NR }
    END {
      seen[root] = 1
      do {
        grew = 0
        for (i = 1; i <= n; i++) if (!(p[i] in seen) && (q[i] in seen)) { seen[p[i]] = 1; grew = 1 }
      } while (grew)
      for (k in seen) print k
    }'
}

# _gl_winpids <pid>: on MSYS, the Windows pids of <pid> and of every MSYS process below it by MSYS's own parent links (an MSYS
# process that another execs is not its child by Windows's: the Windows tree alone loses it), one per line.
_gl_winpids() {
  ps -e 2> /dev/null | awk -v root="$1" '
    NR > 1 { p[NR] = $1; q[NR] = $2; w[$1] = $4; n = NR }
    END {
      seen[root] = 1
      do {
        grew = 0
        for (i = 2; i <= n; i++) if (!(p[i] in seen) && (q[i] in seen)) { seen[p[i]] = 1; grew = 1 }
      } while (grew)
      for (k in seen) if (k in w) print w[k]
    }'
}

# _gl_report <pid>: the command line and CPU seconds of every process in the tree of <pid>, one indented line each.
_gl_report() {
  if [ "$_GL_WIN" -eq 1 ]; then
    local roots
    roots="$( { _gl_winpids "$1"; _gl_winpid "$1"; } | sort -u | paste -sd, - )"
    powershell -NoProfile -Command '
      $ids = @('"$roots"'); $all = @(Get-CimInstance Win32_Process); $grew = $true
      while ($grew) { $grew = $false
        foreach ($p in $all) { if (($ids -contains $p.ParentProcessId) -and -not ($ids -contains $p.ProcessId)) { $ids += $p.ProcessId; $grew = $true } } }
      foreach ($p in $all) { if ($ids -contains $p.ProcessId) {
        $g = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
        "      pid={0} ppid={1} cpu={2:N1}s {3}" -f $p.ProcessId, $p.ParentProcessId, $g.CPU, ($p.CommandLine -replace "\s+", " ") } }' 2>/dev/null |
      tr -d '\r' | cut -c1-300
  else
    local pids
    pids="$(_gl_descendants "$1" | paste -sd, -)"
    [ -n "$pids" ] || return 0
    ps -o pid= -o ppid= -o etime= -o time= -o args= -p "$pids" 2>/dev/null | awk '{
      printf "      pid=%s ppid=%s elapsed=%s cpu=%s", $1, $2, $3, $4
      $1 = $2 = $3 = $4 = ""; sub(/^ +/, ""); print " " $0 }' | cut -c1-300
  fi
}

# _gl_kill_tree <pid>: <pid> and everything below it dead.
_gl_kill_tree() {
  local pid="$1" victim
  if [ "$_GL_WIN" -eq 1 ]; then
    local win
    for win in $( { _gl_winpids "$pid"; _gl_winpid "$pid"; } | sort -u); do
      MSYS2_ARG_CONV_EXCL='*' taskkill /T /F /PID "$win" > /dev/null 2>&1 || true
    done
    kill -KILL "$pid" 2> /dev/null || true
  else
    local all
    all="$(_gl_descendants "$pid")"
    kill -KILL -- "-$pid" 2> /dev/null || true
    for victim in $all; do kill -KILL "$victim" 2> /dev/null || true; done
  fi
}

# _gl_wait <pid> <limit seconds> <label> <fail text> [<log file>]: waits for the background job <pid> and returns its status.
# Past <limit> seconds the tree is reported and killed, _GL_TIMED_OUT is 1 and the status is 124; <fail text> and the
# processes still running are printed first. Every GATE_HEARTBEAT seconds the job is still running, a line says so; with a
# <log file>, only when nothing was written to it in that time (a gate's whole output is in its log, which a lane prints at
# the end), and the line shows the log's last line, which names the section and the fixture the gate is in.
_gl_wait() {
  local pid="$1" limit="$2" label="$3" failtext="$4" log="${5:-}" rc=0 started=$SECONDS beat="${GATE_HEARTBEAT:-300}" next elapsed tick=0 nap marker=""
  next=$((SECONDS + beat))
  _GL_TIMED_OUT=0
  if [ -n "$log" ]; then marker="$(mktemp)" || marker=""; fi
  while kill -0 "$pid" 2> /dev/null; do
    elapsed=$((SECONDS - started))
    if [ "$elapsed" -ge "$limit" ]; then
      _GL_TIMED_OUT=1
      _gl_say "    FAIL: $failtext did not end within $limit s: $label"
      [ -z "$log" ] || _gl_say "      its log ends: $(tail -n 1 "$log" 2> /dev/null | cut -c1-200)"
      _gl_say "      still running:"
      _gl_say "$(_gl_report "$pid")"
      _gl_kill_tree "$pid"
      wait "$pid" 2> /dev/null || true
      [ -z "$marker" ] || rm -f "$marker"
      return 124
    fi
    if [ "$SECONDS" -ge "$next" ]; then
      if [ -n "$marker" ] && [ "$log" -nt "$marker" ]; then
        : > "$marker"   # written to since the last look: not silent
      else
        _gl_say "    ... still running after $elapsed s: $label"
        [ -z "$log" ] || _gl_say "      its log ends: $(tail -n 1 "$log" 2> /dev/null | cut -c1-200)"
        _gl_say "$(_gl_report "$pid" | tail -n 4)"
      fi
      next=$((SECONDS + beat))
    fi
    # Short runs end within a few polls; a long one polls once a second.
    tick=$((tick + 1))
    if [ "$tick" -le 20 ]; then nap=0.05; elif [ "$tick" -le 60 ]; then nap=0.25; else nap=1; fi
    sleep "$nap"
  done
  wait "$pid" 2> /dev/null || rc=$?
  [ -z "$marker" ] || rm -f "$marker"
  return "$rc"
}

# _gl_label <command...>: what a run is called in a FAIL line: the program and the first .iyi file it was given.
_gl_label() {
  local prog="${1##*/}" arg
  shift
  for arg in "$@"; do
    case "$arg" in
      *.iyi) printf '%s %s\n' "$prog" "${arg##*/}"; return 0 ;;
    esac
  done
  printf '%s\n' "$prog${1:+ $1}"
}

# gate_run <command...>: <command> with its standard streams as the caller gave them, under GATE_RUN_LIMIT seconds. Its
# status, or 124 when it did not end in time (its tree killed, the FAIL line printed).
gate_run() {
  local limit="${GATE_RUN_LIMIT:-1800}" label rc=0
  label="$(_gl_label "$@")"
  "$@" &
  _gl_wait "$!" "$limit" "$label" "compiler run" || rc=$?
  return "$rc"
}
