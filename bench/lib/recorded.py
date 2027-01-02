#!/usr/bin/env python3
"""The compiler written in Crystal, which the gates compare iyi with, as recorded answers.

    bench/lib/hosted ARGS...                     # in place of that compiler
    python3 bench/lib/recorded.py run NAME ...   # in place of a program it built

That compiler is not in the tree any more. What it answered to each question a gate asks is kept under
bench/expected/NAME/: what it wrote on stdout and stderr, its exit status, and the files it left. NAME is the
program the question is about (an oracle's source, a fixture); the file name holds a digest of the command line
and of every generated input, so a gate that asks a new question finds no answer and says so.

A `build` or `run` of the compiler written in iyi, or of a program of bench/ that imports it, is not a comparison:
it is run with this checkout's `bin/iyi`. Every other command is answered from the record, and a `build` that made a
program makes a stand-in whose runs are answered from the record too.

To record an answer again after the port's behaviour was changed on purpose, write the new words into the
file the failing gate names, or delete the answer and run the gate with IYI_RECORD=1, IYI_RECORD_COMPILER naming
the compiler that answers: its answer is what the gate will hold the port to.
"""
import gzip
import hashlib
import json
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent.parent
EXPECTED = REPO / "bench" / "expected"
WINDOWS = os.name == "nt" or sys.platform in ("msys", "cygwin")
# `fill` records only what has no answer yet, and replays the rest: a gate's broken copies ask questions its
# clean runs do not.
FILL = os.environ.get("IYI_RECORD") == "fill"
RECORD = os.environ.get("IYI_RECORD") == "1" or FILL
LARGE = 1 << 16
HOST = {"linux": "linux", "darwin": "darwin"}.get(sys.platform, "windows")
# The targets whose modules are recorded beside this host's, from one machine.
TARGETS = {"darwin": "aarch64-apple-darwin", "windows": "x86_64-pc-windows-msvc"}


def native(path):
    path = str(path)
    if WINDOWS and path.startswith("/"):
        path = subprocess.run(["cygpath", "-m", path], capture_output=True, text=True).stdout.strip() or path
    return path.replace("\\", "/")


def temporary():
    """What mktemp makes: one name under a temporary directory, under any template."""
    roots = {os.environ.get("TMPDIR") or "", tempfile.gettempdir(), "/tmp"}
    roots |= {native(os.path.realpath(root)) for root in roots if root}
    roots |= {native(root) for root in roots if root}
    under = "|".join(re.escape(root.rstrip("/")) for root in sorted(roots, key=len, reverse=True) if root.rstrip("/"))
    return re.compile(r"(?:(?:%s)/+[^/\s\"'=:;,()]+|(?:[A-Za-z]:)?[^\s\"'=:;,()]*?/(?:tmp|T)\.[A-Za-z0-9_]{6,})" % under)


class Places:
    """The paths that differ between checkouts and runs, written as names and read back."""

    def __init__(self):
        self.repo = sorted({str(REPO), native(REPO)}, key=len, reverse=True)
        self.temps = []
        self.temporary = temporary()

    def name(self, text):
        for repo in self.repo:
            text = text.replace(repo, "@REPO@")

        def temp(match):
            found = match.group(0)
            if found not in self.temps:
                self.temps.append(found)
            return "@TMP%d@" % self.temps.index(found)

        return self.temporary.sub(temp, text)

    def fill(self, text):
        text = text.replace("@REPO@", native(REPO))
        for index, found in enumerate(self.temps):
            text = text.replace("@TMP%d@" % index, found)
        return text

    def name_bytes(self, data):
        # An object file is kept as it is: a name of another length in it would move what it points at.
        if b"\0" in data:
            return data
        return self.name(data.decode("utf-8", "surrogateescape")).encode("utf-8", "surrogateescape")

    def fill_bytes(self, data):
        if b"\0" in data:
            return data
        return self.fill(data.decode("utf-8", "surrogateescape")).encode("utf-8", "surrogateescape")


SOURCES = (".iyi", ".cr", ".mod", ".sum", ".json", ".eiy", ".lock")
# What of the environment a recorded program's answer may turn on.
ASKED_ENV = ("IYI_GC_GROWTH", "IYI_CHAOS", "IYI_WORKERS", "IYI_GATE_", "IYI_NATIVE_", "IYI_HEAP_")


def nested(path, places):
    """A directory a gate made inside its scratch directory: a project, not the scratch directory itself."""
    return re.fullmatch(r"@TMP\d+@/.+", places.name(path).replace("\\", "/")) is not None


def digest_path(path, places):
    """A generated input's content, a file or a tree."""
    total = hashlib.sha256()
    if os.path.isfile(path):
        with open(path, "rb") as handle:
            total.update(places.name_bytes(handle.read()))
    else:
        for found in sorted(Path(path).rglob("*")):
            if found.suffix in SOURCES and found.is_file():
                total.update(found.relative_to(path).as_posix().encode())
                total.update(places.name_bytes(found.read_bytes()))
    return total.hexdigest()


def question(kind, args, places):
    """The key of one question: its words with places named, and what its generated inputs hold."""
    named = [places.name(a) for a in args]
    for index, arg in enumerate(named[1:], 1):
        if named[index - 1] in ("-o", "--output"):
            # A gate may number an output by its process, by chance or by a hash of its source's path.
            named[index] = re.sub(r"-(\d+|[0-9a-f]{8})(?=(\.\w+)?$)", "-N", arg)
    asked = [kind, named]
    for arg, name, before in zip(args, named, [""] + named):
        if before in ("-o", "--output"):
            continue
        if "@TMP" in name and os.path.exists(arg) and not arg.endswith((".exe", ".cr")) and not os.access(arg, os.X_OK):
            # A generated program imports what stands beside it.
            beside = os.path.dirname(os.path.abspath(arg))
            asked.append(digest_path(beside if arg.endswith(".iyi") and nested(beside, places) else arg, places))
        elif name.startswith("@REPO@/bench/") and arg.endswith(SOURCES) and not arg.endswith(".cr") and os.path.isfile(arg):
            # A changed fixture is a new question: never an old answer for it.
            asked.append(digest_path(arg, places))
    for variable in ("IYI_PATH",):
        value = os.environ.get(variable)
        if value:
            value = places.name(value)
            if value != "@REPO@/src":
                asked.append([variable, value])
                for entry in os.environ[variable].split(";" if WINDOWS else ":"):
                    if "@TMP" in places.name(entry) and os.path.isdir(entry):
                        asked.append(digest_path(entry, places))
    # The compiler names files from $PWD when it is another spelling of the directory (through a link, a trailing /).
    spelled = os.environ.get("PWD")
    if spelled and spelled != os.getcwd():
        asked.append(["PWD", places.name(spelled)])
    here = places.name(os.getcwd())
    if here != "@REPO@":
        asked.append(["cwd", here])
        if kind == "compiler" and nested(os.getcwd(), places):
            asked.append(digest_path(os.getcwd(), places))
    if kind != "compiler":
        env = sorted([k, places.name(v)] for k, v in os.environ.items() if k.startswith(ASKED_ENV))
        if env:
            asked.append(env)
    return hashlib.sha256(json.dumps(asked).encode()).hexdigest()[:12]


def slug(args):
    """A file name a reader can place: the last inputs the question names."""
    words = []
    for arg in reversed(args):
        base = os.path.basename(arg.rstrip("/"))
        if base.endswith((".iyi", ".cr", ".ll", ".txt", ".eiy")) or (not words and re.fullmatch(r"[A-Za-z0-9_-]{2,40}", base)):
            words.append(re.sub(r"[^A-Za-z0-9_.-]", "-", base))
        if len(words) == 2:
            break
    return "-".join(reversed(words))[:60] or "answer"


def answer_path(name, args, key):
    return EXPECTED / name / ("%s-%s" % (slug(args), key))


def used(path):
    """IYI_RECORD_HITS names a file that gets each answer asked for: what no gate asked for can go."""
    log = os.environ.get("IYI_RECORD_HITS")
    if log:
        with open(log, "a") as handle:
            handle.write(path.relative_to(REPO).as_posix() + "\n")


def write_kept(file, data):
    """Write a recorded file, compressed when large: a module of a whole prelude is some megabytes."""
    if len(data) > LARGE:
        file, data = file.with_name(file.name + ".gz"), gzip.compress(data, 9, mtime=0)
    file.write_bytes(data)
    return file.name


def read_kept(file):
    data = file.read_bytes()
    return gzip.decompress(data) if file.name.endswith(".gz") else data


def store(path, places, rc, out, err, files):
    used(path)
    # The first answer stands: a gate asks the unchanged question before any broken copy of its input does.
    if path.with_name(path.name + ".meta").is_file():
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    for old in path.parent.glob(path.name + ".*"):
        old.unlink()
    meta = {}
    if rc:
        meta["rc"] = rc
    if files:
        meta["files"] = []
        for index, (where, data) in enumerate(files):
            stored = write_kept(path.with_name("%s.%d" % (path.name, index)), places.name_bytes(data))
            meta["files"].append([places.name(where), stored])
    for suffix, data in ((".out", out), (".err", err)):
        if data:
            write_kept(path.with_name(path.name + suffix), places.name_bytes(data))
    path.with_name(path.name + ".meta").write_text(json.dumps(meta, indent=1) + "\n")


def replay(path, places, what):
    used(path)
    meta_path = path.with_name(path.name + ".meta")
    if not meta_path.is_file():
        sys.stderr.write("no recorded answer for: %s\n  (%s.*; bench/lib/recorded.py says how one is made)\n"
                         % (" ".join(what), path.relative_to(REPO).as_posix()))
        sys.exit(97)
    meta = json.loads(meta_path.read_text())
    for where, stored in meta.get("files", []):
        target = Path(places.fill(where))
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(places.fill_bytes(read_kept(path.parent / stored)))
    for stream, suffix in ((sys.stdout, ".out"), (sys.stderr, ".err")):
        kept = path.with_name(path.name + suffix)
        if not kept.is_file():
            kept = path.with_name(path.name + suffix + ".gz")
        if kept.is_file():
            stream.flush()
            stream.buffer.write(places.fill_bytes(read_kept(kept)))
            stream.flush()
    return meta.get("rc", 0)


def stand_in(program, name):
    """A program at `program` whose runs are answered from the record of `name`."""
    Path(program).parent.mkdir(parents=True, exist_ok=True)
    real = ""
    if RECORD:
        real = program + ".recorded-real"
        os.replace(program, real)
        real = "IYI_RECORD_REAL='%s' " % real
    with open(program, "w", newline="\n") as handle:
        handle.write('#!/bin/sh\n%sexec "%s" "%s" run "%s" "$@"\n'
                     % (real, native(sys.executable), native(__file__), name))
    os.chmod(program, os.stat(program).st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


def is_program(path):
    """An executable of ELF, Mach-O or PE: not an object, which a gate reads as bytes."""
    try:
        with open(path, "rb") as handle:
            head = handle.read(20)
    except OSError:
        return False
    if head[:4] == b"\x7fELF":
        return int.from_bytes(head[16:18], "little") in (2, 3)
    if head[:4] == b"\xcf\xfa\xed\xfe":
        return int.from_bytes(head[12:16], "little") == 2
    return head[:2] == b"MZ"


def snapshot(directories):
    seen = {}
    for directory in directories:
        for base, names, files in os.walk(directory):
            names[:] = [n for n in names if "cache" not in n and n not in ("lib", ".build", "src")]
            for name in files:
                path = os.path.join(base, name)
                try:
                    status = os.stat(path)
                except OSError:
                    continue
                seen[path] = (status.st_mtime_ns, status.st_size)
    return seen


def option(args, *names):
    for index, arg in enumerate(args):
        if arg in names and index + 1 < len(args):
            return args[index + 1]
        for name in names:
            if name.startswith("--") and arg.startswith(name + "="):
                return arg[len(name) + 1:]
    return None


def source_of(args):
    for arg in reversed(args):
        if arg.endswith((".iyi", ".cr")):
            return arg.replace("\\", "/")
    return None


def is_port_build(args):
    """A build of a tool of the port's: nothing is compared by it."""
    source = source_of(args)
    if args[:1] not in (["build"], ["run"]) or source is None:
        return False
    own = re.search(r"(^|/)(src/compiler/.*\.iyi|bench/[^/]+\.iyi|tools/[^/]+/[^/]+\.iyi)$", source) is not None
    if not own and os.path.isfile(source):
        with open(source, encoding="utf-8", errors="replace") as handle:
            own = re.search(r"(?m)^import compiler/", handle.read()) is not None
    return (own and not any(a == "--emit" or a.startswith(("--emit=", "--cross-compile")) or a == "--no-codegen" for a in args))


def recording_compiler(source):
    if source and source.endswith(".cr"):
        return [str(REPO / "bin" / "crystal")]
    named = os.environ.get("IYI_RECORD_COMPILER")
    if not named:
        sys.exit("recorded.py: IYI_RECORD=1 needs IYI_RECORD_COMPILER, the compiler whose answers are recorded")
    return [named]


def ask(command, args, places, directories):
    """The recording compiler's answer: status, streams and the files it left."""
    before = snapshot(directories)
    env = dict(os.environ)
    env.pop("IYI_RECORD", None)
    done = subprocess.run(command + args, capture_output=True, env=env)
    # bin/crystal says which compiler it used: not part of the answer.
    done.stderr = re.sub(rb"(?m)^Using compiled compiler at .*\n", b"", done.stderr)
    files = []
    output = option(args, "-o", "--output")
    program = output is not None and is_program(output)
    # A build's own objects are its business; an object asked for is what the gate reads.
    skipped = (".pdb", ".dwarf", ".recorded-real") + ((".o", ".obj") if program else ())
    for path, mark in sorted(snapshot(directories).items()):
        if before.get(path) != mark and not (program and path == output) and not path.endswith(skipped):
            with open(path, "rb") as handle:
                files.append((path, handle.read()))
    sys.stdout.buffer.write(done.stdout)
    sys.stdout.buffer.flush()
    sys.stderr.buffer.write(done.stderr)
    return done.returncode, done.stdout, done.stderr, files


def watched(args, places):
    """Where a compile may leave something a gate reads: beside its output and in its artifact directory."""
    places_named = [option(args, "-o", "--output"), option(args, "--emit-iyimod")]
    found = set()
    if places_named[0]:
        found.add(os.path.dirname(os.path.abspath(places_named[0])))
    if places_named[1]:
        os.makedirs(places_named[1], exist_ok=True)
        found.add(os.path.abspath(places_named[1]))
    if "--emit" in args or not found:
        if "@TMP" in places.name(os.getcwd()):
            found.add(os.getcwd())
    return found


def compiler(args):
    if is_port_build(args):
        iyi = str(REPO / "bin" / "iyi")
        if WINDOWS:
            return subprocess.call(["sh", iyi] + args)
        os.execv(iyi, [iyi] + args)
    places = Places()
    source = source_of(args)
    name = os.path.splitext(os.path.basename(source))[0] if source else (args[0] if args else "none")
    output = option(args, "-o", "--output")
    emits = any(a == "--emit" or a.startswith("--emit=") for a in args)
    per_host = emits and "--target" not in args and not any(a.startswith("--target=") for a in args)
    key = question("compiler", args, places)
    path = answer_path(name, args, key + ("." + HOST if per_host and HOST != "linux" else ""))
    builds = args[:1] == ["build"] and output is not None and "--no-codegen" not in args
    meta = path.with_name(path.name + ".meta")
    # A program is built again when filling: its runs may ask what no record holds.
    answered = FILL and meta.is_file() and "program" not in json.loads(meta.read_text())
    if RECORD and not answered:
        if per_host and HOST == "linux":
            for host, triple in TARGETS.items():
                scratch = list(args[1:])
                rc, out, err, files = ask(recording_compiler(source), ["build", "--cross-compile", "--target", triple] + scratch,
                                          places, watched(args, places))
                store(answer_path(name, args, key + "." + host), places, rc, out, err,
                      [(w, d) for w, d in files if w.endswith(".ll")])
        rc, out, err, files = ask(recording_compiler(source), args, places, watched(args, places))
        program = builds and rc == 0 and is_program(output)
        first = not meta.is_file()
        store(path, places, rc, out, err, files)
        if program:
            kept = json.loads(meta.read_text())
            kept["program"] = places.name(output)
            if first:
                meta.write_text(json.dumps(kept, indent=1) + "\n")
            stand_in(output, "%s/%s" % (name, path.name))
        return rc
    rc = replay(path, places, args)
    program = json.loads(meta.read_text()).get("program")
    if program:
        stand_in(places.fill(program), "%s/%s" % (name, path.name))
    return rc


def run(name, args):
    """One run of a program that compiler built."""
    places = Places()
    key = question("run " + name, args, places)
    try:
        if stat.S_ISREG(os.fstat(0).st_mode):
            key = hashlib.sha256(key.encode() + places.name_bytes(os.pread(0, 1 << 24, 0))).hexdigest()[:12]
    except (OSError, AttributeError):
        pass
    path = answer_path(name.split("/")[0], args, key)
    real = os.environ.get("IYI_RECORD_REAL")
    if real and not (FILL and path.with_name(path.name + ".meta").is_file()):
        before = snapshot({a for a in map(os.path.dirname, args) if a and "@TMP" in places.name(a)})
        done = subprocess.run([real] + args, capture_output=True)
        files = []
        for arg in args:
            if "@TMP" in places.name(arg) and os.path.isfile(arg) and before.get(arg) != snapshot({os.path.dirname(arg)}).get(arg):
                with open(arg, "rb") as handle:
                    files.append((arg, handle.read()))
        sys.stdout.buffer.write(done.stdout)
        sys.stdout.buffer.flush()
        sys.stderr.buffer.write(done.stderr)
        store(path, places, done.returncode, done.stdout, done.stderr, files)
        return done.returncode
    return replay(path, places, [name] + args)


def main():
    if len(sys.argv) > 2 and sys.argv[1] == "run":
        return run(sys.argv[2], sys.argv[3:])
    if len(sys.argv) > 1 and sys.argv[1] == "compiler":
        return compiler(sys.argv[2:])
    sys.exit(__doc__)


if __name__ == "__main__":
    status = main()
    if status < 0:
        # A program a signal ended ends this one by the same signal.
        sys.stdout.flush()
        sys.stderr.flush()
        signal.signal(-status, signal.SIG_DFL)
        os.kill(os.getpid(), -status)
    sys.exit(status)
