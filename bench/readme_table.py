#!/usr/bin/env python3
"""The figures of README.md's table, for several compilers side by side.

    python3 bench/readme_table.py 0.22.0=OLD/bin/iyi new=NEW/bin/iyi [--runs 7] [--only edit,first,full,hello,run,context] [--json OUT]

Each NAME=COMPILER is the `iyi` of an unpacked archive, which finds its own library. The table's rows and what prints them:

  edit      Developer experience: one module of the 30 edited and rebuilt with artifacts, the same without them, the same
            program as Crystal (`--crystal`, by the first compiler named) and as Go
  first     the same project's first build, nothing cached, artifacts written
  full      BENCHMARKS.md, "The full build": `hello` and the generated pair, each three ways: with an empty cache (Go then
            compiles its own library too), as a program the compiler has not seen beside a warm cache, and with nothing changed
  hello     Performance and Efficiency: the front end alone (`--no-codegen`) on `hello`, the compiler's own start, the size of
            `puts "hello"` built with no flags and the time it runs, and the same program with Crystal's library
  run       Performance: bench/runtime.py's programs, release, each against Crystal's library built by the first compiler
  context   Agentic experience: `mod context` against the sources it stands for (bench/context_pack.py's targets)

The compilers take turns within a round, so what the machine does in the meantime falls on all of them. Every program is run
and all have to print the same. Best and median are printed; the README quotes the best, as bench/incremental.py does. A
compiler that is no release build is refused, and the load of the machine stands above the figures.
"""

import argparse
import json
import os
import pathlib
import platform
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

REPO = pathlib.Path(__file__).resolve().parent.parent
sys.path[:0] = [str(REPO / "bench"), str(REPO / "bench" / "incremental"), str(REPO / "bench" / "build_speed")]
import context_pack  # noqa: E402
import generate_pair  # noqa: E402
import runtime  # noqa: E402
from generate_project import write_project  # noqa: E402

PAIR_TYPES = 300
# As bench/incremental.py: a constant that changes each time, so that no rebuild finds the program as it was.
CONSTANTS = [3, 4, 5, 6, 7, 8]
EXE = ".exe" if os.name == "nt" else ""


def load():
    return f"load {os.getloadavg()[0]:.1f}" if hasattr(os, "getloadavg") else "load unknown"


def machine():
    name = platform.processor() or platform.machine()
    if sys.platform == "darwin":
        name = subprocess.run(["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True).stdout.strip()
    elif os.path.exists("/proc/cpuinfo"):
        name = next((line.split(":")[1].strip() for line in open("/proc/cpuinfo") if line.startswith("model name")), name)
    return f"{name}, {os.cpu_count()} threads, {platform.system()} {platform.release()}"


class Bench:
    def __init__(self, compilers, runs, work):
        self.compilers, self.runs, self.work = compilers, runs, work
        self.env = {key: value for key, value in os.environ.items() if not key.startswith(("IYI_", "CRYSTAL_"))}
        self.go = shutil.which("go") is not None
        self.figures = []
        # Crystal's library links libgc, which a machine may not have.
        self.crystal = work / f"h-crystal{EXE}"
        source = work / "h.cr"
        source.write_text('puts "hello"\n')
        ran = subprocess.run([str(next(iter(compilers.values()))), "build", "--crystal", "-o", str(self.crystal), str(source)],
                             env=dict(self.env, IYI_CACHE_DIR=str(work / "ch-theirs")), capture_output=True, text=True)
        if ran.returncode != 0:
            self.crystal = None
            print("no Crystal column, it does not link here:", next((line for line in (ran.stdout + ran.stderr).splitlines() if "gc" in line), "see --crystal"))

    def call(self, argv, cwd, cache=None, env=None):
        """The seconds *argv* took; one that fails ends the bench."""
        full = dict(self.env, **(env or {}))
        if cache:
            full["IYI_CACHE_DIR"] = str(cache)
        start = time.perf_counter()
        ran = subprocess.run([str(part) for part in argv], cwd=cwd, env=full, capture_output=True, text=True)
        took = time.perf_counter() - start
        if ran.returncode != 0:
            sys.exit(f"{' '.join(map(str, argv))} ended {ran.returncode}:\n{(ran.stdout + ran.stderr)[-1500:]}")
        self.said = ran.stdout
        return took

    def rounds(self, sides, runs=None):
        """{name: seconds of each round}: every side once a round, after one round that does not count."""
        took = {name: [] for name in sides}
        for number in range((runs or self.runs) + 1):
            for name, side in sides.items():
                seconds = side(number)
                if number:
                    took[name].append(seconds)
        return took

    def report(self, row, took, unit="s"):
        scale, digits = (1000, 1) if unit == "ms" else (1, 3)
        for name, seconds in took.items():
            best, middle = min(seconds) * scale, statistics.median(seconds) * scale
            print(f"  {row:44} {name:20} {best:9.{digits}f} {middle:9.{digits}f} {unit}", flush=True)
            self.figures.append({"row": row, "side": name, "best": best, "median": middle, "unit": unit, "runs": len(seconds)})

    def count(self, row, name, value, unit):
        print(f"  {row:44} {name:20} {value:9} {unit}", flush=True)
        self.figures.append({"row": row, "side": name, "value": value, "unit": unit})

    def same(self, what, printed):
        if len(set(printed.values())) != 1:
            sys.exit(f"{what}: not one program, they printed {printed}")

    def edit(self):
        sides, sources, outputs = {}, {}, {}

        def loop(name, root, part, find, argv, cache, env=None):
            # A project of its own: another side's edit is not this one's.
            file = root / part

            def once(number):
                text = file.read_text()
                at = text.index(find) + len(find)
                end = at
                while text[end].isdigit():
                    end += 1
                file.write_text(text[:at] + str(CONSTANTS[number % len(CONSTANTS)]) + text[end:])
                return self.call(argv, root, cache, env)

            self.call(argv, root, cache, env)
            outputs[name] = lambda: subprocess.run(["./out"], cwd=root, capture_output=True, text=True).stdout
            return once

        def project(name):
            work = self.work / f"edit-{name}"
            work.mkdir()
            return write_project(work)

        for name, iyi in self.compilers.items():
            artifacts = ["--emit-iyimod", "mods", "--use-iyimod", "mods"]
            root = project(name)[0]
            self.call([iyi, "build", "--emit-iyimod", "mods", "-o", "out", "main.iyi"], root, self.work / f"c-{name}")
            sides[name] = loop(name, root, "parts/mod0.iyi", "edit_point = ", [iyi, "build", *artifacts, "-o", "out", "main.iyi"], self.work / f"c-{name}")
            root = project(name + "-source")[0]
            sources[name] = loop(name + ", from source", root, "parts/mod0.iyi", "edit_point = ", [iyi, "build", "-o", "out", "main.iyi"], self.work / f"cs-{name}")
        first = next(iter(self.compilers.values()))
        root = project("theirs")[2]
        if self.crystal:
            sides["as Crystal"] = loop("as Crystal", root, "parts/mod0.cr", "edit_point = ", [first, "build", "--crystal", "-o", "out", "main.cr"], self.work / "c-crystal")
        if self.go:
            root = project("go")[1]
            sides["go build"] = loop("go build", root, "parts/mod0/mod0.go", "var editPoint int32 = ", ["go", "build", "-o", "out", "."], None,
                                     {"GOCACHE": str(self.work / "gocache"), "GOFLAGS": "-mod=mod"})
        self.report("one module edited, rebuilt", self.rounds(sides))
        self.report("the same, every module from source", self.rounds(sources))
        self.same("the edit loop", {name: output() for name, output in outputs.items()})

    def first(self):
        def once(argv, root, cache, env=None):
            shutil.rmtree(cache, ignore_errors=True)
            shutil.rmtree(root / "mods", ignore_errors=True)
            return self.call(argv, root, cache, env)

        work = self.work / "first"
        work.mkdir()
        project, go, theirs = write_project(work)
        cache = work / "cache"
        sides = {name: (lambda number, iyi=iyi: once([iyi, "build", "--emit-iyimod", "mods", "-o", "out", "main.iyi"], project, cache)) for name, iyi in self.compilers.items()}
        if self.crystal:
            sides["as Crystal"] = lambda number: once([next(iter(self.compilers.values())), "build", "--crystal", "-o", "out", "main.cr"], theirs, cache)
        if self.go:
            # Go compiles its own library too here, as on a machine that has just installed it.
            sides["go build"] = lambda number: once(["go", "build", "-o", "out", "."], go, cache, {"GOCACHE": str(cache), "GOFLAGS": "-mod=mod"})
        self.report("the first build, nothing cached", self.rounds(sides, 2))

    def full(self):
        medium = self.work / "medium"
        medium.mkdir()
        generate_pair.write_pair(medium, PAIR_TYPES)
        pairs = {
            "hello": (REPO / "samples/iyi/hello.iyi", REPO / "bench/build_speed/hello.go"),
            "the pair": (medium / "medium.iyi", medium / "medium.go"),
        }
        for row, (source, other) in pairs.items():
            def iyi_build(iyi, name, *flags, clean=False):
                if clean:
                    shutil.rmtree(self.work / f"cf-{name}", ignore_errors=True)
                return self.call([iyi, "build", *flags, "-o", self.work / f"full-{name}{EXE}", source], self.work, self.work / f"cf-{name}")

            def go_build(number=None, clean=False):
                if clean:
                    shutil.rmtree(self.work / "gocache", ignore_errors=True)
                if number is not None:
                    # Go keeps the object of a file it has seen: a comment makes it a new one, and its library stays built.
                    (self.work / "main.go").write_text(other.read_text() + f"\n// {number}\n")
                return self.call(["go", "build", "-o", self.work / f"full-go{EXE}", "main.go"], self.work, None, {"GOCACHE": str(self.work / "gocache"), "GOFLAGS": "-mod=mod"})

            compilers = self.compilers.items()
            empty = {name: (lambda number, iyi=iyi, name=name: iyi_build(iyi, name, "--force", clean=True)) for name, iyi in compilers}
            fresh = {name: (lambda number, iyi=iyi, name=name: iyi_build(iyi, name, "--force")) for name, iyi in compilers}
            same = {name: (lambda number, iyi=iyi, name=name: iyi_build(iyi, name)) for name, iyi in compilers}
            if self.go:
                empty["go build"] = lambda number: go_build(number, clean=True)
                fresh["go build"] = go_build
                # The case bench/build_speed.py calls warm: Go neither compiles nor links here (`go build -x`).
                same["go build"] = lambda number: go_build()
            self.report(f"{row}: the cache empty", self.rounds(empty, 3))
            self.report(f"{row}: the program new, the cache warm", self.rounds(fresh))
            self.report(f"{row}: nothing changed", self.rounds(same))

    def hello(self):
        sample = REPO / "samples/iyi/hello.iyi"
        self.report("the compiler starts (`version`)", self.rounds({name: (lambda number, iyi=iyi: self.call([iyi, "version"], self.work)) for name, iyi in self.compilers.items()}, self.runs * 3), "ms")
        self.report("hello, the front end alone", self.rounds({name: (lambda number, iyi=iyi, name=name: self.call([iyi, "build", "--force", "--no-codegen", sample], self.work, self.work / f"ch-{name}")) for name, iyi in self.compilers.items()}, self.runs * 3), "ms")

        source = self.work / "h.iyi"
        source.write_text('module h\n\nputs "hello"\n')
        programs = {}
        for name, iyi in self.compilers.items():
            programs[name] = self.work / f"h-{name}{EXE}"
            self.call([iyi, "build", "-o", programs[name], source], self.work, self.work / f"ch-{name}")
        if self.crystal:
            programs["Crystal's library"] = self.crystal
        for name, program in programs.items():
            self.count('`puts "hello"`, no flags: the binary', name, os.path.getsize(program), "bytes")
        for name, iyi in self.compilers.items():
            release = self.work / f"hr-{name}{EXE}"
            self.call([iyi, "build", "--release", "-o", release, source], self.work, self.work / f"ch-{name}")
            self.count('`puts "hello"`, --release: the binary', name, os.path.getsize(release), "bytes")
        printed = {}

        def start(name, program):
            took = self.call([program], self.work)
            printed[name] = self.said
            return took

        self.report("the same binary, started and ended", self.rounds({name: (lambda number, name=name, program=program: start(name, program)) for name, program in programs.items()}, 200), "ms")
        self.same("hello", printed)

    def run(self):
        first = next(iter(self.compilers.values()))
        for title, body in runtime.PROGRAMS.items():
            stem = title.replace(" ", "_")
            source = self.work / f"{stem}.iyi"
            lines = [line[6:] if line.startswith("      ") else line for line in body.strip("\n").split("\n")]
            source.write_text("module bench\n\n" + "\n".join(lines) + "\n")
            programs = {name: (iyi, []) for name, iyi in self.compilers.items()}
            if self.crystal:
                programs["Crystal's library"] = (first, ["--crystal"])
            sides, printed = {}, {}
            for number, (name, (iyi, flags)) in enumerate(programs.items()):
                program = self.work / f"{stem}-{number}{EXE}"
                self.call([iyi, "build", *flags, "--release", "-o", program, source], self.work, self.work / f"cr-{number}")

                def once(_, name=name, program=program):
                    took = self.call([program], self.work)
                    printed[name] = self.said
                    return took

                sides[name] = once
            took = self.rounds(sides)
            self.report(title + ", --release", took)
            self.same(title, printed)
            if self.crystal:
                crystal = min(took["Crystal's library"])
                print("  " + " " * 44 + " against Crystal's library: " + ", ".join(f"{name} {min(took[name]) / crystal:.2f}x" for name in self.compilers))

    def context(self):
        for entry, closure in context_pack.TARGETS.items():
            raw = sum((REPO / file).stat().st_size for file in closure)
            for name, iyi in self.compilers.items():
                self.call([iyi, "mod", "context", entry], REPO, self.work / f"cc-{name}")
                self.count(f"mod context {pathlib.Path(entry).name}, of its sources", name, round(100 * len(self.said.encode()) / raw), "%")


def main():
    rows = ["edit", "first", "full", "hello", "run", "context"]
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("compilers", nargs="+", metavar="NAME=COMPILER")
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--only", default=",".join(rows))
    parser.add_argument("--json")
    options = parser.parse_args()
    chosen = options.only.split(",")
    if set(chosen) - set(rows):
        parser.error(f"--only takes {', '.join(rows)}")

    compilers = {}
    print(f"machine: {machine()}; {load()}")
    for given in options.compilers:
        name, _, path = given.partition("=")
        compiler = pathlib.Path(path).expanduser().resolve()
        if not path or not compiler.exists():
            parser.error(f"NAME=COMPILER, not {given!r}")
        said = subprocess.run([str(compiler), "--version"], capture_output=True, text=True).stdout
        if "not built in release mode" in said:
            sys.exit(f"{name} is no release build, and its seconds would say how it was built")
        print(f"{name}: {said.splitlines()[0]}, {compiler.stat().st_size:,} bytes")
        compilers[name] = compiler
    if shutil.which("go"):
        print(subprocess.run(["go", "version"], capture_output=True, text=True).stdout.strip())
    else:
        print("no Go here: its column is left out")

    with tempfile.TemporaryDirectory(prefix="iyi-readme-") as work:
        bench = Bench(compilers, options.runs, pathlib.Path(work))
        for row in chosen:
            print(f"\n{row:46} {'':20} {'best':>9} {'median':>9}    {load()}")
            getattr(bench, row)()
    print(f"\nat the end: {load()}")
    if options.json:
        with open(options.json, "w") as out:
            json.dump({"machine": machine(), "compilers": {name: str(path) for name, path in compilers.items()}, "figures": bench.figures}, out, indent=1)


if __name__ == "__main__":
    main()
