#!/usr/bin/env python3
"""Programs for arm64 Linux, built on x86-64 Linux by the port and run where a runner is (bench/native_arm_linux_exercise.sh).

  native_arm_linux.py build PORT OUT [--set corpus|std|runtime|all] [--mode default|release]... [--jobs N] [--only NAME]... [--answers FILE]
      builds each program for x86_64-linux-gnu and for aarch64-linux-gnu, runs the first and keeps in OUT the second and
      what the first printed and ended with. The same refusal for both targets is counted; any other difference is a fault.
      --answers takes what x86-64 answers from an earlier OUT/programs.json and builds for arm64 alone
  native_arm_linux.py run OUT [--runner 'qemu-aarch64'] [--port PORT] [--jobs N] [--repeat N] [--only NAME]...
      runs what OUT holds and compares. The runtime's own exercises, whose numbers are the machine's, are held to the
      sentence they end with instead; --repeat runs those N times. The few that keep files beside their source are built
      again with PORT when the tree they were built in is not here

Exit status: 0 when everything agrees, 1 when something does not, 2 when nothing was compared.
"""
import argparse
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
MODES = {"default": [], "release": ["--release"]}
# name: (source, flags, arguments, the status it ends with, a sentence it must print, can it run under emulation)
RUNTIME = {
    "hello": ("samples/iyi/hello.iyi", [], [], 0, "HELLO, IYI!", True),
    "concurrency": ("bench/concurrency_exercise.iyi", [], [], 0, "every property held", True),
    "floor": ("bench/thread_floor.iyi", [], ["2", "20"], 0, "every property held", True),
    "threads": ("bench/thread_exercise.iyi", [], ["4"], 0, "every property held", True),
    # QEMU on x86-64 lets a load-acquire pass the store-release before it, which Arm does not, and the workers' idle wait
    # rests on that order: a wake is lost there now and then and the program hangs.
    "parallel": ("bench/parallel_exercise.iyi", [], ["--watch=300000"], 0, "every property held", False),
    "migrate": ("bench/parallel_migrate.iyi", [], ["channels", "loops", "--watch=300000"], 0, "every property held", False),
    "runtime": ("bench/runtime_exercise.iyi", [], [], 0, "every property held", True),
    "mark": ("bench/mark_exercise.iyi", [], [], 0, "all mark checks passed", True),
    "root": ("bench/root_exercise.iyi", [], [], 0, "all root checks passed", True),
    # Measures how long the pool idles.
    "sweep": ("bench/sweep_exercise.iyi", [], [], 0, "all sweep checks passed", False),
    "subset_threads": ("bench/fixtures/calls_c_tls_threads.iyi", [], [], 0, "main: 70, thread: 7\n", True),
    "stack_root": ("bench/fixtures/native_stack_root.iyi", [], [], 0, "every register's object is still there", True),
    # A thread-local read hoisted out of a loop is the fault `migrate` looks for: it has to be seen.
    "hoisted": ("bench/parallel_migrate.iyi", ["-Dparallel_hoisted_tls"], ["loops"], 1, "named another thread than the one the task was on", True),
    # On musl the collector finds a class variable in .bss alone.
    "static_roots": ("bench/fixtures/static_roots.iyi", [], [], 0, "\n".join([
        "node 42 < second 42 < third 42", "pair 42", "42", "text first 42", "number first 42", "list 42", "called 42", "early 1 and 42",
        "name 0,name 42", "constant 1 < under it 1", "constant pair 1", "42 kept"]), True),
    # Starts itself, which an emulator registered with nothing cannot follow.
    "process": ("bench/std_process_exercise.iyi", [], [], 0, "ALL CHECKS PASSED", False),
    # Reads in /proc/self/smaps a flag an emulator does not pass on.
    "arena": ("bench/arena_exercise.iyi", [], [], 0, "every check passed", False),
}
# What is built and run for musl too. There the x86-64 program is held to the same sentence.
MUSL = ("static_roots", "threads", "parallel")
# These keep files beside their source, where the tree was when they were built.
IN_PLACE = ("std.std_eiy_exercise", "std.std_html_exercise", "std.std_io_exercise", "std.std_mtc_exercise")
# These print the machine's name or the user's, or ask more where the user is not root, as the one that builds them in CI is: their
# last line and their status are compared.
MACHINE = ("std.std_system_exercise", "std.std_user_exercise", "std.std_file_exercise", "std.std_file_utils_exercise")
# Nothing is hoisted in the default mode.
RELEASE_ONLY = ("hoisted",)
# A panic's frames, and what an arm64 image has to get right (the notes in the fixtures say what).
OWN = ("bench/std_debug_cross.iyi", "bench/fixtures/arm_linux_image.iyi", "bench/fixtures/arm_linux_far_tls.iyi")
NO_PRELUDE = ("bench/fixtures/low", "bench/fixtures/arm_linux_far_tls")
ABI_PRELUDE = ("lowglob_cvar_lazy", "lowglob_cvar_lazy_aggregate", "lowglob_cvar_lazy_inherited", "lowglob_cvar_lazy_tls")


def programs(kind):
    """The programs of a set, as (name, source, flags, entry of RUNTIME or None)."""
    if kind == "all":
        return [program for one in ("corpus", "std", "runtime") for program in programs(one)]
    if kind == "runtime":
        gnu = [("runtime." + name, row[0], row[1], name) for name, row in RUNTIME.items()]
        return gnu + [("musl." + name, RUNTIME[name][0], RUNTIME[name][1], name) for name in MUSL]
    if kind == "std":
        directory = os.path.join(ROOT, "bench")
        sources = sorted(f"bench/{name}" for name in os.listdir(directory) if re.fullmatch(r"std_\w+_exercise\.iyi", name))
        sources.remove("bench/std_process_exercise.iyi")
        return [("std." + os.path.basename(source)[:-4], source, [], None) for source in sources]
    # Every fixture and sample the pipeline gate runs on x86-64 Linux, and a panic's frames.
    found = [("corpus." + os.path.basename(source)[:-4], source, [], None) for source in OWN]
    with open(os.path.join(ROOT, "bench", "selfhost_pipeline.floor"), encoding="utf-8") as floor:
        for line in floor:
            row = re.match(r"(\S+)@linux-x86_64 run-equal$", line)
            if row and not row[1].startswith("src/"):
                found.append(("corpus." + os.path.basename(row[1])[:-4], row[1], [], None))
    return found


def run(command, directory, limit, env=None):
    try:
        done = subprocess.run(command, cwd=directory, stdin=subprocess.DEVNULL, capture_output=True, timeout=limit, env=env)
        return done.returncode, done.stdout, done.stderr
    except subprocess.TimeoutExpired as ended:
        return "still running after %d s" % limit, ended.stdout or b"", ended.stderr or b""


def run_program(command, own, limit, root):
    """Runs a program in a directory of its own, which holds its temporary files too: two of one exercise name theirs alike.
    std/file_utils also keeps files on a second device, so it gets a directory of its own there."""
    os.makedirs(own, exist_ok=True)
    env = dict(os.environ, TMPDIR=own)
    other = tempfile.mkdtemp(dir="/dev/shm") if os.path.isdir("/dev/shm") else None
    if other:
        env["FILE_UTILS_OTHER_DEVICE"] = other
    status, *said = run(command, own, limit, env)
    shutil.rmtree(own, ignore_errors=True)
    texts = (some.decode(errors="replace").replace(own, "OWN").replace(root, "ROOT") for some in said)
    if not other:
        return status, *texts
    shutil.rmtree(other, ignore_errors=True)
    return status, *(text.replace(other, "SHM") for text in texts)


def aside(said):
    """What a program printed, numbers aside: its times and addresses are the machine's."""
    return re.sub(r"0x[0-9a-f]+|\d+(\.\d+)?", "N", said)


def build_one(options, program, mode):
    name, source, flags, runtime = program
    key = f"{name}.{mode}"
    env = dict(os.environ)
    env.setdefault("IYI_PATH", os.path.join(ROOT, "src"))
    prelude = []
    if source.startswith(NO_PRELUDE):
        prelude = ["--prelude", "empty"]
        if os.path.basename(source)[:-4] in ABI_PRELUDE:
            prelude = ["--prelude", "iyi/prelude"]
            env["IYI_PATH"] = os.path.join(ROOT, "bench", "fixtures", "lowglob_abi") + os.pathsep + env["IYI_PATH"]
    known = options.known.get(key) if options.known else None
    musl = name.startswith("musl.")
    said = {"x86_64": None}
    for target in ("aarch64",) if known else ("x86_64", "aarch64"):
        out = os.path.join(options.out, f"{key}.{target}")
        status, stdout, stderr = run([options.port, "build", "--no-color", *prelude, *flags, *MODES[mode], "--target", target + ("-linux-musl" if musl else "-linux-gnu"), "-o", out, source], ROOT, 900, env)
        told = (stdout + stderr).decode(errors="replace").replace(target, "ARCH")
        said[target] = None if status == 0 else f"{status}: {told[-400:]}"
    if said["x86_64"] != said["aarch64"]:
        return key, None, f"the builds differ: x86_64 {said['x86_64']!r}, aarch64 {said['aarch64']!r}"
    if said["x86_64"]:
        return key, None, None
    host = os.path.join(options.out, key + ".x86_64")
    if known:
        return key, dict(known, root=ROOT), None
    # A panic names its source files, where they were as the program was built.
    kept = {"program": key + ".aarch64", "runtime": runtime, "root": ROOT}
    fault = None
    if runtime is None or musl:
        status, stdout, stderr = run_program([host, *(RUNTIME[runtime][2] if runtime else [])], os.path.join(options.out, key + ".d"), 300, ROOT)
        if musl:
            fault = judge(key, kept, status, stdout, stderr)[0]
        elif name.startswith("std.") and status != 0:
            # Every one of these ends with 0; a few hold a time to a bound, which a busy host misses.
            status, stdout, stderr = run_program([host], os.path.join(options.out, key + ".d"), 300, ROOT)
            fault = f"ended with {status} twice: {(stdout + stderr)[-400:]!r}" if status != 0 else None
            kept.update(status=status, stdout=stdout, stderr=stderr)
        else:
            kept.update(status=status, stdout=stdout, stderr=stderr)
    os.remove(host)
    return key, kept, fault and "on x86-64: " + fault


def build(options):
    os.makedirs(options.out, exist_ok=True)
    options.known = {}
    if options.answers:
        with open(options.answers, encoding="utf-8") as earlier:
            options.known = json.load(earlier)
    wanted = [(program, mode) for program in programs(options.set) for mode in options.mode or list(MODES)
              if not (program[3] in RELEASE_ONLY and mode != "release")
              and (not options.only or program[0] in options.only)]
    table, refused, bad = {}, 0, 0
    with concurrent.futures.ThreadPoolExecutor(options.jobs) as pool:
        for key, kept, fault in pool.map(lambda one: build_one(options, *one), wanted):
            if fault:
                bad += 1
                print(f"  {key}: {fault}")
            elif kept is None:
                refused += 1
                print(f"  {key}: refused for both")
            else:
                table[key] = kept
    with open(os.path.join(options.out, "programs.json"), "w", encoding="utf-8") as out:
        json.dump(table, out, indent=1)
    print(f"built {len(table)} programs for aarch64 Linux, {refused} refused for both targets, {bad} for one of them")
    return 1 if bad else 0 if table else 2


def judge(key, kept, status, stdout, stderr):
    """Why a run is not what it must be, or None; and whether only numbers differ."""
    if kept["runtime"]:
        _, _, _, wanted, sentence, _ = RUNTIME[kept["runtime"]]
        if status != wanted:
            return f"ended with {status}, not {wanted}: {(stdout + stderr)[-400:]!r}", False
        return (None if sentence in stdout + stderr else f"does not say {sentence!r}: {(stdout + stderr)[-400:]!r}"), False
    if status != kept["status"]:
        return f"ended with {status}, x86-64 with {kept['status']}: {(stdout + stderr)[-400:]!r}", False
    if key.rsplit(".", 1)[0] in MACHINE:
        last = [said.rstrip().rsplit("\n", 1)[-1] for said in (stdout, kept["stdout"])]
        return (None if last[0] == last[1] else f"ends in {last[0]!r}, x86-64 in {last[1]!r}"), False
    numbers = False
    for said, wanted in ((stdout, kept["stdout"]), (stderr, kept["stderr"])):
        if said == wanted:
            continue
        numbers = True
        if aside(said) != aside(wanted):
            lines = zip((aside(said) + "\n").split("\n"), (aside(wanted) + "\n").split("\n"))
            at = next((pair for pair in lines if pair[0] != pair[1]), ("", ""))
            return f"prints {at[0][:200]!r}, x86-64 {at[1][:200]!r}", False
    return None, numbers


def run_one(options, key, kept):
    out = os.path.abspath(options.out)
    program = os.path.join(out, kept["program"])
    root = kept["root"]
    if root != ROOT and key.rsplit(".", 1)[0] in IN_PLACE:
        name, mode = key.rsplit(".", 1)
        program, root = program + ".here", ROOT
        status, *said = run([options.port, "build", "--no-color", *MODES[mode], "-o", program, f"bench/{name[4:]}.iyi"], ROOT, 900,
                            dict(os.environ, IYI_PATH=os.path.join(ROOT, "src")))
        if status != 0:
            return key, [f"does not build here: {b''.join(said).decode(errors='replace')[-400:]}"], False
    os.chmod(program, 0o755)
    arguments = RUNTIME[kept["runtime"]][2] if kept["runtime"] else []
    faults, numbers = [], False
    for turn in range(options.repeat if kept["runtime"] else 1):
        own = os.path.join(out, f"{key}.{turn}.d")
        fault, only = judge(key, kept, *run_program([*options.runner, program, *arguments], own, options.limit, root))
        numbers = numbers or only
        if fault:
            faults.append(f"run {turn + 1}: {fault}")
    return key, faults, numbers


def run_all(options):
    with open(os.path.join(options.out, "programs.json"), encoding="utf-8") as built:
        table = json.load(built)
    limited = 0
    for key in list(table):
        name = table[key]["runtime"]
        if options.only and key not in options.only and key.rsplit(".", 1)[0] not in options.only:
            del table[key]
        elif options.runner and name and not RUNTIME[name][5]:
            print(f"  {key}: not run, it needs a real arm64 kernel")
            limited += 1
            del table[key]
        elif table[key]["root"] != ROOT and not options.port and key.rsplit(".", 1)[0] in IN_PLACE:
            print(f"  {key}: not run, it needs --port: {table[key]['root']} is not here")
            limited += 1
            del table[key]
    equal = numbered = bad = 0
    # The runtime's exercises use every processor there is: one after another, behind the rest.
    groups = [([one for one in table.items() if not one[1]["runtime"]], options.jobs), ([one for one in table.items() if one[1]["runtime"]], 1)]
    for rows, jobs in groups:
        with concurrent.futures.ThreadPoolExecutor(jobs) as pool:
            for key, faults, numbers in pool.map(lambda one: run_one(options, *one), rows):
                if faults:
                    bad += 1
                    print(f"  {key}: {len(faults)} of {options.repeat if table[key]['runtime'] else 1} wrong; {faults[0]}", flush=True)
                else:
                    equal += 1
                    numbered += numbers
                    if table[key]["runtime"]:
                        print(f"  {key}: {options.repeat} of {options.repeat} runs held", flush=True)
    print(f"ran {equal + bad} programs on aarch64 Linux: {equal} as they must be ({numbered} of them numbers aside), {bad} not, {limited} not run")
    return 1 if bad else 0 if equal else 2


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    make = commands.add_parser("build")
    make.add_argument("port", type=os.path.abspath)
    make.add_argument("out", type=os.path.abspath)
    make.add_argument("--set", default="all", choices=("corpus", "std", "runtime", "all"))
    make.add_argument("--mode", action="append", choices=tuple(MODES))
    make.add_argument("--jobs", type=int, default=2)
    make.add_argument("--only", action="append")
    make.add_argument("--answers")
    go = commands.add_parser("run")
    go.add_argument("out")
    go.add_argument("--runner", type=str.split, default=[])
    go.add_argument("--port", type=os.path.abspath)
    go.add_argument("--jobs", type=int, default=2)
    go.add_argument("--repeat", type=int, default=1)
    go.add_argument("--limit", type=int, default=900)
    go.add_argument("--only", action="append")
    options = parser.parse_args()
    return build(options) if options.command == "build" else run_all(options)


if __name__ == "__main__":
    sys.exit(main())
