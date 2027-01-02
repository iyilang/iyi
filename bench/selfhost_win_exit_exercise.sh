#!/usr/bin/env bash
# Proves a process of the port's tool ends when it says it does, on Windows too: the compile tool refuses a fixture and
# exits 1, over and over, and not one run hangs.
#
#   bash bench/selfhost_win_exit_exercise.sh
#
# On Windows the C library's `exit` is `ExitProcess`, which ends every other thread of the process first. The tool runs
# its phases on threads of its own, and a collection of theirs that had suspended the main thread (`SuspendThread`, the
# whole of Windows' stop-the-world) when the kernel ended it left the main thread suspended for ever: one thread, state
# Wait/Suspended, no CPU. One refusal in about sixty hung (the pipeline gates run the tool on hundreds of refusals, and four
# Windows shards hung at the CI job's four hours), and nothing a gate could see said why. The tool ends with the runtime's
# own `exit`, which keeps the runtime lock (so no stop begins) and ends the process with `TerminateProcess`.
#
# 0. No file under src/compiler declares or calls the C library's exit.
# 1. The tool, built from this tree, run on a fixture the port refuses (compile_cvar_typed_value_refused: a class variable the port cannot type, which hosted refuses too) RUNS
#    times, PARALLEL at a time, each under RUN_LIMIT seconds: every run exits 1 with its refusal, none hangs.
# 2. The C library's exit put back into the tool is caught by section 0's check.
# 3. A program that allocates on four threads while a fifth collects back to back (bench/fixtures/exit_stress.iyi) and ends at
#    once by `exit`, by an unhandled raise or by returning from `main`, is run as often: none hangs. Ended by the C library's
#    exit instead, on Windows, a run in some seventeen to three hundred hangs (the load decides): the control shows the stress
#    sees the hazard, and says so when the load of the machine hides it.
#
# Environment: WIN_EXIT_RUNS (default 1500), WIN_EXIT_PARALLEL (4), WIN_EXIT_LIMIT (20, seconds per run); the control uses 300 runs
# of 10 seconds.
set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
. "$REPO/bench/lib/host.sh" || exit 1
require_test_host || exit 1
REPO_NATIVE="$(native_path "$REPO")" || exit 1
IYI="${IYI_COMPILER:-$REPO/bench/lib/hosted}"
WORK="$(mktemp -d)"
WORK_NATIVE="$(native_path "$WORK")" || exit 1
export IYI_PATH="$REPO_NATIVE/src"
trap 'rm -rf "$WORK"' EXIT
. "$REPO/bench/lib/mutation.sh"
exec 9>&1
status=0
RUNS="${WIN_EXIT_RUNS:-1500}"
PARALLEL="${WIN_EXIT_PARALLEL:-4}"
LIMIT="${WIN_EXIT_LIMIT:-20}"

case "$HOST_ID" in
  darwin-arm64) PORT_TARGET=aarch64-apple-darwin ;;
  linux-x86_64) PORT_TARGET=x86_64-unknown-linux-gnu ;;
  windows-x86_64) PORT_TARGET=x86_64-pc-windows-msvc ;;
  *) echo "FAIL: the native back end has no target for $HOST_ID"; exit 1 ;;
esac

# stress CWD EXPECTED_STATUS COMMAND...: the command RUNS times, PARALLEL at a time, each under LIMIT seconds, from CWD.
# 0 when every run ended with EXPECTED_STATUS; 1 when a run did not end in time (`decisive: N of M runs did not end ...`,
# the first one's process list), or ended with another status.
stress() {
  local cwd="$1" want="$2"
  shift 2
  (cd "$cwd" && "$PY" - "$RUNS" "$PARALLEL" "$LIMIT" "$want" "$@" <<'PY'
import os, subprocess, sys, threading
from concurrent.futures import ThreadPoolExecutor
runs, parallel, limit, want = int(sys.argv[1]), int(sys.argv[2]), float(sys.argv[3]), int(sys.argv[4])
command = sys.argv[5:]
hung = []
other = {}
lock = threading.Lock()

def release_suspended(pid):
    """A process that a collector suspended the main thread of and then lost is Wait/Suspended with no one to resume it, and
    the kernel cannot end it (ExitProcess already took the other threads): resume its threads from here, so it ends."""
    import ctypes
    from ctypes import wintypes
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel32.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
    kernel32.OpenThread.restype = wintypes.HANDLE
    class ThreadEntry(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("usage", wintypes.DWORD), ("tid", wintypes.DWORD), ("owner", wintypes.DWORD),
                    ("base", wintypes.LONG), ("delta", wintypes.LONG), ("flags", wintypes.DWORD)]
    snapshot = kernel32.CreateToolhelp32Snapshot(0x4, 0)  # TH32CS_SNAPTHREAD
    entry = ThreadEntry()
    entry.size = ctypes.sizeof(entry)
    more = kernel32.Thread32First(snapshot, ctypes.byref(entry))
    while more:
        if entry.owner == pid:
            handle = kernel32.OpenThread(0x2, False, entry.tid)  # THREAD_SUSPEND_RESUME
            if handle:
                for _ in range(8):
                    if kernel32.ResumeThread(handle) <= 1:
                        break
                kernel32.CloseHandle(handle)
        more = kernel32.Thread32Next(snapshot, ctypes.byref(entry))
    kernel32.CloseHandle(snapshot)

def kill_tree(child):
    if os.name == "nt":
        subprocess.run(["taskkill", "/F", "/T", "/PID", str(child.pid)], capture_output=True)
        release_suspended(child.pid)
    else:
        child.kill()

def one(i):
    child = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        rc = child.wait(timeout=limit)
    except subprocess.TimeoutExpired:
        kill_tree(child)
        try:
            child.wait(timeout=30)
        except subprocess.TimeoutExpired:
            pass  # not ended even so: left alone, counted all the same
        with lock:
            hung.append(i)
        return
    if rc != want:
        with lock:
            other[rc] = other.get(rc, 0) + 1

with ThreadPoolExecutor(parallel) as pool:
    list(pool.map(one, range(runs)))
if hung:
    print("decisive: %d of %d runs did not end within %d s (the process was left alive, as by a suspended thread)" % (len(hung), runs, limit))
    sys.exit(1)
if other:
    print("decisive: runs ended with another status than %d: %s" % (want, other))
    sys.exit(1)
sys.exit(0)
PY
  )
}

echo "== 0. No source of the compiler ends the process with the C library's exit"
# Declared as `fun exit` in a `lib` and called as `LibC.exit(...)`, as the tools did, it is ExitProcess on Windows. One way out:
# the prelude's `exit(status)`. A planted file, whose code and whose comment both name it, shows the check sees the code only.
no_c_exit() {
  local found
  found="$(grep -rnE '^[^#]*(LibC\.exit\(|fun exit\()' --include='*.iyi' "$1" || true)"
  [ -z "$found" ] || { printf '%s\n' "$found" | head -5; return 1; }
}
if no_c_exit "$REPO/src/compiler"; then
  echo "  no file of src/compiler declares or calls the C library's exit"
else
  echo "  FAIL: a file of src/compiler ends the process with the C library's exit (above): call exit(status), the prelude's"
  status=1
fi
mkdir -p "$WORK/planted"
printf '# LibC.exit(1) in a comment is no call\n' > "$WORK/planted/comment.iyi"
if no_c_exit "$WORK/planted"; then
  printf 'lib LibC\n  fun exit(status : Int32) : NoReturn\nend\nLibC.exit(1)\n' > "$WORK/planted/call.iyi"
  if no_c_exit "$WORK/planted" > /dev/null; then
    echo "  FAIL: the check does not see a declared and called C exit"
    status=1
  else
    echo "  caught: a planted declaration and call of the C library's exit (its comment alone is not)"
  fi
else
  echo "  FAIL: the check takes a comment for a call"
  status=1
fi

echo
echo "== 1. The compile tool refuses a fixture and exits $RUNS times: none hangs"
build_tool() {
  "$IYI" build -o "$WORK_NATIVE/$1$EXE" "$REPO_NATIVE/src/compiler/tools/compile_native.iyi" > "$WORK/$1.build.log" 2>&1 || {
    echo "INVALID: the tool did not build"
    cat "$WORK/$1.build.log"
    return 2
  }
}
refusal_runs() {
  local rc=0
  stress "$REPO" 1 "$WORK/$1$EXE" "$REPO_NATIVE/bench/fixtures/compile_cvar_typed_value_refused.iyi" -o "$WORK_NATIVE/refusal$EXE" --pipeline typed \
    --probe-phase --target "$PORT_TARGET" || rc=$?
  return "$rc"
}
if build_tool tool; then
  if refusal_runs tool; then
    echo "  $RUNS refusals of compile_cvar_typed_value_refused.iyi: every run exited 1, none hung"
  else
    echo "  FAIL: the tool hangs or ends otherwise on a refusal"
    status=1
  fi
else
  status=1
fi

echo
echo "== 2. The check of section 0 sees the C library's exit come back into the tool"
prove_mutation "a refusal ends the tool with the C library's exit" "$REPO/src/compiler/tools/compile_native.iyi" \
  $'    STDERR.puts "iyi-compile-native: #{message}"\n    exit(1)' \
  $'    STDERR.puts "iyi-compile-native: #{message}"\n    LibC.exit(1)' \
  -- no_c_exit "$REPO/src/compiler/tools" || status=1

echo
echo "== 3. A program that allocates on four threads while a fifth collects back to back, and ends at once: by exit, by an"
echo "==    unhandled raise, by returning from main: none hangs; by the C library's exit (the control, Windows): some run does"
if "$IYI" build -o "$WORK_NATIVE/exit_stress$EXE" "$REPO_NATIVE/bench/fixtures/exit_stress.iyi" > "$WORK/exit_stress.build.log" 2>&1; then
  for mode in exit raise return; do
    want=1
    [ "$mode" != return ] || want=0
    if stress "$REPO" "$want" "$WORK/exit_stress$EXE" "$mode" 0; then
      echo "  $RUNS runs ended by $mode while threads allocated and collected: none hung"
    else
      echo "  FAIL: ended by $mode under collections, a run hung or ended otherwise"
      status=1
    fi
  done
  if [ "$HOST_OS" = windows ]; then
    # The control shows the stress can see the hazard: the C library's exit is ExitProcess, which ends the collector thread
    # that had just suspended the main thread. It is a race of microseconds: one run in seventeen hangs on a quiet machine,
    # one in three hundred when every core is busy, and one run at a time sees it more often than four. So the control runs
    # one at a time, in rounds of 300 (ten seconds a run) up to three, and stops at the first hang. A hang seen in any round
    # shows the stress sees the hazard; none in 900 runs is no failure (the load decides, not the code under test), and says
    # so: the deterministic proofs are section 0 and section 2.
    seen=0
    round=1
    while [ "$round" -le 3 ] && [ "$seen" -eq 0 ]; do
      if RUNS=300 LIMIT=10 PARALLEL=1 stress "$REPO" 1 "$WORK/exit_stress$EXE" libc 0 > "$WORK/control.out"; then
        round=$((round + 1))
      else
        seen=1
      fi
    done
    if [ "$seen" -eq 1 ]; then
      echo "  control: $(cat "$WORK/control.out")"
    else
      echo "  control: no run ended by the C library's exit hung in 900 (a race of microseconds that the load of this machine hides; the zeros above show less than they do on a quiet one)"
    fi
  else
    host_limited "selfhost_win_exit: the C library's exit ends the other threads first on Windows only, so the control that hangs runs there only"
  fi
else
  echo "INVALID: exit_stress did not build"
  cat "$WORK/exit_stress.build.log"
  status=1
fi

echo
if [ "$status" -eq 0 ]; then
  echo "SELFHOST WINDOWS EXIT CHECKS PASSED"
else
  echo "SOME SELFHOST WINDOWS EXIT CHECKS FAILED"
fi
exit "$status"
