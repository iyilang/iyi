"""How much work a program does, and a bound on it in place of a bound on seconds.

    python3 work.py cost RUNS EXE [ARG...]              the work of EXE, the least of RUNS runs
    python3 work.py bounded MOST PREFIX EXE [ARG...]    EXE, ended once it has done more than MOST

A gate that says "in under 15 seconds" says another thing on every machine: a broken copy that took 16 on an M2 Pro takes
9 on an M6, and is not caught there. The work is told in instructions on macOS (`proc_pid_rusage`), which are the same on
a fast core and a slow one, in cycles on Windows and in CPU time on Linux, and the bound is a multiple of what a run
beside it cost on the same machine. A macOS host that counts no instructions (a virtual machine) answers CPU time too.
Only the process itself is counted while it runs. The numbers are compared with their own host's alone, so they carry no
unit.

`cost` prints the number. `bounded` is bench/lib/bounded_run.sh's contract with work in place of seconds:
bench/lib/work_bound.sh says it.
"""
import ctypes
import os
import signal
import subprocess
import sys
import time

# Each system's done(process) is the work of a process so far, and ended(process) whether it is over; on POSIX one that is
# over is left to be waited for, so that all it did can still be asked.

# A program that waits does no work, so no bound on work ends it: past this it is reported as not observed.
WALL_SECONDS = 1800

if sys.platform == "darwin":
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib", use_errno=True)

    class Usage(ctypes.Structure):
        # rusage_info_v4 (sys/resource.h): the uuid, then 64-bit counts, of which 0 and 1 are the user and system time and 29
        # the instructions. The buffer is longer than the 36 the kernel fills.
        _fields_ = [("uuid", ctypes.c_uint8 * 16), ("counts", ctypes.c_uint64 * 64)]

    def done(process):
        usage = Usage()
        if libproc.proc_pid_rusage(process.pid, 4, ctypes.byref(usage)) != 0:
            return 0
        return usage.counts[29] or usage.counts[0] + usage.counts[1]

    libc = ctypes.CDLL(None, use_errno=True)

    def ended(process):
        # A Mac's own Python 3.9 has no os.waitid. P_PID, and WEXITED | WNOHANG | WNOWAIT; siginfo_t is 104 bytes, and its
        # fourth int is the process, 0 while there is none to tell of.
        info = (ctypes.c_int * 32)()
        if libc.waitid(1, process.pid, ctypes.byref(info), 0x4 | 0x1 | 0x20) != 0:
            raise OSError(ctypes.get_errno(), "waitid")
        return info[3] != 0
elif sys.platform == "win32":
    from ctypes import wintypes

    def done(process):
        # Cycles: the times of a process move in steps of 15.6 ms, and a short run took none of them.
        cycles = ctypes.c_uint64()
        if not ctypes.windll.kernel32.QueryProcessCycleTime(wintypes.HANDLE(int(process._handle)), ctypes.byref(cycles)):
            return 0
        return cycles.value

    def ended(process):
        return process.poll() is not None
else:
    TICK = 10**9 // os.sysconf("SC_CLK_TCK")

    def done(process):
        try:
            with open("/proc/%d/stat" % process.pid, encoding="ascii", errors="replace") as stat:
                fields = stat.read().rpartition(")")[2].split()
        except OSError:
            return 0
        return (int(fields[11]) + int(fields[12])) * TICK

    def ended(process):
        return os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None


def run(command, most, stdout, stderr):
    """(what became of it, its status, its work): "ended", "bound" or "wall"."""
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
                               start_new_session=sys.platform != "win32")
    started, what, nap, work = time.monotonic(), "ended", 0.002, 0
    while not ended(process):
        work = done(process)
        if most is not None and work > most:
            what = "bound"
            break
        if time.monotonic() - started > WALL_SECONDS:
            what = "wall"
            break
        time.sleep(nap)
        nap = min(nap * 1.5, 0.05)
    work = max(work, done(process))
    if what != "ended":
        if sys.platform == "win32":
            process.kill()
        else:
            os.killpg(process.pid, signal.SIGKILL)
    if sys.platform == "linux":
        # To the microsecond, where /proc tells hundredths of a second.
        _, status, usage = os.wait4(process.pid, 0)
        process.returncode = os.waitstatus_to_exitcode(status)
        work = max(work, int((usage.ru_utime + usage.ru_stime) * 10**9))
    status = process.wait()
    if what == "ended" and most is not None and work > most:
        what = "bound"
    return what, 128 - status if status < 0 else status, work


def main(verb, amount, *rest):
    if verb == "cost":
        least = None
        for _ in range(int(amount)):
            what, status, work = run(rest, None, subprocess.DEVNULL, subprocess.DEVNULL)
            if what != "ended" or status != 0 or work <= 0:
                sys.exit("work: %s %s, status %d, work %d" % (rest[0], what, status, work))
            least = work if least is None else min(least, work)
        print(least)
        return 0
    prefix, command = rest[0], rest[1:]
    with open(prefix + ".out", "wb") as out, open(prefix + ".err", "wb") as err:
        what, status, work = run(command, int(amount), out, err)
    for name, said in (("status", status), ("work", work)):
        with open("%s.%s" % (prefix, name), "w", encoding="ascii") as file:
            file.write("%d\n" % said)
    if what == "wall":
        print("work: %s did not end in %d s and did not do the work it may" % (command[0], WALL_SECONDS), file=sys.stderr)
    return {"ended": 0, "bound": 1, "wall": 2}[what]


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except Exception as error:  # Python's own exit status for it is 1, which says "past the bound"
        print("work: %s: %s" % (type(error).__name__, error), file=sys.stderr)
        sys.exit(2)
