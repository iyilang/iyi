#!/usr/bin/env python3
"""Differential run: each program, built by the hosted compiler and by the port's tool at the default tier, -O0 and
--release, prints the same stdout, writes the same first line of stderr and exits with the same status.

usage: native_release_diff.py WORK HOSTED TOOL REPO --target TRIPLE [--exe .exe] [--tiers a,b,c] [--jobs N] [--list FILE] [--report FILE] PROGRAM...
A program the hosted compiler refuses, or that does not finish or does not repeat its own output when run twice, is
set aside and counted. A program with a .out beside it is held to that text instead: the hosted compiler's own build has the fault it is
about. A program the port refuses is counted and listed: a refusal is legal, a difference is not, and neither is a panic.
Exit 0 when nothing differs, 1 when any build's output or status differs from the hosted program's."""
import concurrent.futures
import hashlib
import os
import signal
import subprocess
import sys
import time

TARGET = []  # set from --target: the triple the port's tool builds for (its default is aarch64-apple-darwin everywhere)
SUFFIX = ""  # ".exe" on Windows
# Seconds a build of the port's tool may take. One program of the corpus holds the compiler's own body checker: its --release
# build is 90 s and 5.4 GB on an idle machine (the same before and after a change to the back end), and passed 600 s beside
# five other builds.
BUILD_LIMIT = 600
BUILD_LIMITS = {"bodies_forward_block_key_probe.iyi": 2400}
TIER_FLAGS = {"default": [], "O0": ["-O0"], "release": ["--release"]}


# A broken copy's program may allocate without end until its seconds are up: two of them held 11.5 GB together on Windows (the
# mutant "a slot compared with a constant is subtracted from"), and beside another gate's compiler that is more than a CI
# runner has: three Windows shards with this gate lost their runner and every log. A program here needs under 300 MB.
MEMORY_LIMIT = 2 << 30
JOB = None
# It may start threads without end as well, and then no process of the runner starts another: "Cannot fork" ended two gates of
# the other lane (run 51834756164, Linux shard 7), which a runner's root is not held from by RLIMIT_NPROC. A program here has
# a few threads for each core. It is given this many, its children's among them, and is ended when it is seen with more.
CROWD_LIMIT = 1000


def crowd(process):
    """How many threads PROCESS and the processes it started have: Linux by session, Windows the process's own."""
    count = 0
    if sys.platform == "linux":
        for pid in os.listdir("/proc"):
            if pid.isdigit():
                try:
                    with open(f"/proc/{pid}/stat") as stat:
                        fields = stat.read().rpartition(")")[2].split()
                except OSError:
                    continue
                if int(fields[3]) == process.pid:  # its session
                    count += int(fields[17])
    elif os.name == "nt":
        import ctypes
        from ctypes import wintypes

        class Entry(ctypes.Structure):
            _fields_ = [("size", wintypes.DWORD), ("usage", wintypes.DWORD), ("thread", wintypes.DWORD),
                        ("owner", wintypes.DWORD), ("base", wintypes.LONG), ("delta", wintypes.LONG), ("flags", wintypes.DWORD)]

        k = ctypes.WinDLL("kernel32")
        k.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
        k.Thread32First.argtypes = k.Thread32Next.argtypes = [wintypes.HANDLE, ctypes.POINTER(Entry)]
        k.CloseHandle.argtypes = [wintypes.HANDLE]
        snapshot = k.CreateToolhelp32Snapshot(4, 0)  # TH32CS_SNAPTHREAD
        entry = Entry(size=ctypes.sizeof(Entry))
        more = k.Thread32First(snapshot, ctypes.byref(entry))
        while more:
            count += entry.owner == process.pid
            more = k.Thread32Next(snapshot, ctypes.byref(entry))
        k.CloseHandle(snapshot)
    return count


def memory_job():
    """A Windows job object that lets no process in it commit more than MEMORY_LIMIT, nor start more than CROWD_LIMIT."""
    import ctypes
    from ctypes import wintypes

    class Basic(ctypes.Structure):
        _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                    ("LimitFlags", wintypes.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
                    ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wintypes.DWORD),
                    ("Affinity", ctypes.c_size_t), ("PriorityClass", wintypes.DWORD), ("SchedulingClass", wintypes.DWORD)]

    class Extended(ctypes.Structure):
        _fields_ = [("Basic", Basic), ("IoInfo", ctypes.c_uint64 * 6), ("ProcessMemoryLimit", ctypes.c_size_t),
                    ("JobMemoryLimit", ctypes.c_size_t), ("PeakProcessMemoryUsed", ctypes.c_size_t),
                    ("PeakJobMemoryUsed", ctypes.c_size_t)]

    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateJobObjectW.argtypes = [ctypes.c_void_p, wintypes.LPCWSTR]
    k.CreateJobObjectW.restype = wintypes.HANDLE
    k.SetInformationJobObject.argtypes = [wintypes.HANDLE, ctypes.c_int, ctypes.c_void_p, wintypes.DWORD]
    k.AssignProcessToJobObject.argtypes = [wintypes.HANDLE, wintypes.HANDLE]
    job = k.CreateJobObjectW(None, None)
    limits = Extended()
    limits.Basic.LimitFlags = 0x100 | 0x8  # JOB_OBJECT_LIMIT_PROCESS_MEMORY, JOB_OBJECT_LIMIT_ACTIVE_PROCESS
    limits.Basic.ActiveProcessLimit = CROWD_LIMIT
    limits.ProcessMemoryLimit = MEMORY_LIMIT
    if not job or not k.SetInformationJobObject(job, 9, ctypes.byref(limits), ctypes.sizeof(limits)):
        raise ctypes.WinError(ctypes.get_last_error())

    def hold(process):
        # One that has ended already needs no limit.
        if not k.AssignProcessToJobObject(job, int(process._handle)) and process.poll() is None:
            raise ctypes.WinError(ctypes.get_last_error())
    return hold


def run(path, limit):
    """What a program prints, says first on stderr and ends with; a word for it when it is ended instead, None when it cannot run."""
    try:
        process = subprocess.Popen([path], stdout=subprocess.PIPE, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL,
                                   cwd=os.path.dirname(path), start_new_session=os.name != "nt")
    except OSError:
        return None
    with process:
        if JOB:
            JOB(process)
        end = time.monotonic() + limit
        while True:
            try:
                out, err = process.communicate(timeout=0.2)
                break
            except subprocess.TimeoutExpired:
                late = time.monotonic() >= end
                threads = 0 if late else crowd(process)
                if late or threads > CROWD_LIMIT:
                    if os.name == "nt":
                        process.kill()
                    else:
                        os.killpg(process.pid, signal.SIGKILL)
                    return "did not finish" if late else f"had {threads} threads"
    err = err.decode("utf-8", "replace").splitlines()
    return out, (err[0] if err else ""), process.returncode


def process(task):
    program, work, hosted, tool, repo, tiers = task
    stem = os.path.basename(program)[:-4]
    name = stem + "-" + hashlib.sha1(program.encode()).hexdigest()[:8]
    env = dict(os.environ)
    env["IYI_PATH"] = os.path.join(repo, "src")
    env["IYI_CACHE_DIR"] = os.path.join(work, "cache", name)
    clean = {k: v for k, v in os.environ.items() if k != "IYI_PATH"}
    clean["IYI_CACHE_DIR"] = os.path.join(work, "cache-hosted", name)
    ref_exe = os.path.join(work, "exe", name + ".hosted" + SUFFIX)
    os.makedirs(os.path.dirname(ref_exe), exist_ok=True)
    rows = []
    if os.path.exists(program[:-4] + ".out"):
        with open(program[:-4] + ".out", "rb") as text:
            reference = (text.read().replace(b"\r\n", b"\n"), "", 0)
    else:
        try:
            built = subprocess.run([hosted, "build", program, "-o", ref_exe], stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, env=clean, timeout=300)
        except subprocess.TimeoutExpired:
            return [("set-aside", program, "hosted build timed out")]
        if built.returncode != 0 or not os.path.exists(ref_exe):
            return [("set-aside", program, "hosted refuses")]
        reference = run(ref_exe, 20)
        again = run(ref_exe, 20) if isinstance(reference, tuple) else None
        if again is None or again != reference:
            os.remove(ref_exe)
            return [("set-aside", program, "hosted program does not finish or does not repeat itself")]
    for tier in tiers:
        exe = os.path.join(work, "exe", f"{name}.{tier}{SUFFIX}")
        try:
            built = subprocess.run([tool, program, "-o", exe] + TARGET + TIER_FLAGS[tier], stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, env=env,
                                   timeout=BUILD_LIMITS.get(os.path.basename(program), BUILD_LIMIT), cwd=os.path.dirname(program))
        except subprocess.TimeoutExpired:
            rows.append(("differs", program, f"[{tier}] the port's build did not finish"))
            continue
        if built.returncode != 0 or not os.path.exists(exe):
            text = built.stdout.decode("utf-8", "replace").strip().splitlines()
            # A tool that stops in the middle has refused nothing: it says no to a program in a sentence of its own.
            # Behind the panic comes where it was, and on a Mac the calls that led there.
            said = [line for line in text if line.startswith(("iyi: panic: ", "iyi-compile-native: "))]
            if said and said[-1].startswith("iyi: panic: "):
                rows.append(("differs", program, f"[{tier}] {said[-1][:200]}"))
                continue
            rows.append(("port-refuses", program, f"[{tier}] " + (text[-1][:200] if text else "no output")))
            continue
        got = run(exe, 20)
        if got != reference:
            detail = (got or "cannot be run") if not isinstance(got, tuple) else (
                f"status {got[2]} (hosted {reference[2]}), stderr {got[1]!r} (hosted {reference[1]!r}), "
                f"stdout {'equal' if got[0] == reference[0] else 'differs'}")
            rows.append(("differs", program, f"[{tier}] {detail}"))
        else:
            rows.append(("equal", program, f"[{tier}]"))
        os.remove(exe)
    if os.path.exists(ref_exe):
        os.remove(ref_exe)
    return rows


def main():
    args = sys.argv[1:]
    work, hosted, tool, repo = args[:4]
    rest = args[4:]
    tiers = ["default", "O0", "release"]
    jobs = 1
    report = None
    programs = []
    k = 0
    while k < len(rest):
        if rest[k] == "--target":
            TARGET[:] = ["--target", rest[k + 1], "--pipeline", "typed", "--prelude"]
            k += 2
        elif rest[k] == "--exe":
            global SUFFIX
            SUFFIX = rest[k + 1]
            k += 2
        elif rest[k] == "--tiers":
            tiers = rest[k + 1].split(",")
            k += 2
        elif rest[k] == "--jobs":
            jobs = int(rest[k + 1])
            k += 2
        elif rest[k] == "--report":
            report = rest[k + 1]
            k += 2
        elif rest[k] == "--list":
            programs += [line.strip() for line in open(rest[k + 1]) if line.strip()]
            k += 2
        else:
            programs.append(rest[k])
            k += 1
    if not TARGET:
        sys.exit("native_release_diff.py: --target names the triple the tool builds for")
    if os.name == "nt":
        global JOB
        JOB = memory_job()
    os.makedirs(work, exist_ok=True)
    counts = {"equal": 0, "differs": 0, "port-refuses": 0, "set-aside": 0}
    programs_equal = 0
    lines = []
    programs = [os.path.abspath(p) for p in programs]
    work, hosted, tool, repo = (os.path.abspath(v) for v in (work, hosted, tool, repo))
    # A compiler that does not run, or finds no library, is not one that refuses every program.
    probe = os.path.join(work, "probe.iyi")
    open(probe, "w").write("puts 1\n")
    if process((probe, work, hosted, tool, repo, []))[0:1] == [("set-aside", probe, "hosted refuses")]:
        sys.exit(f"native_release_diff.py: {hosted} does not build `puts 1` here")
    tasks = [(p, work, hosted, tool, repo, tiers) for p in programs]
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
        for rows in pool.map(process, tasks):
            for kind, program, detail in rows:
                counts[kind] += 1
                if kind != "equal":
                    lines.append(f"{kind}\t{program}\t{detail}")
                    if kind == "differs":
                        print(f"DIFFERS {program} {detail}", flush=True)
            if rows and all(r[0] == "equal" for r in rows):
                programs_equal += 1
    if report:
        open(report, "w").write("\n".join(lines) + "\n")
    print(f"differential: {len(programs)} programs, {programs_equal} equal at every tier; builds: {counts['equal']} equal, "
          f"{counts['differs']} differ, {counts['port-refuses']} refused by the port, {counts['set-aside']} set aside "
          f"(hosted refuses or not repeatable)")
    sys.exit(1 if counts["differs"] else 0)


main()
