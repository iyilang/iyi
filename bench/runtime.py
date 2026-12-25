#!/usr/bin/env python3
"""What an iyi program costs at run time, against the same program in Crystal and, where there is one, in Go.

    python3 bench/runtime.py 0.22.0=OLD/bin/iyi new=NEW/bin/iyi --crystal crystal --go go \\
        --plb2 ../iyi-benchmarks/runtime/plb2 --metric ../iyi-metric --metric-cr ../crystal-metric/metric.cr \\
        [--modes release,plain] [--only small,quiet,plb2,metric] [--runs 5] [--json OUT]

Each NAME=COMPILER is the `iyi` of an unpacked archive. Four tables, for each mode (`--release`, and the build with no flags):

  small     the four programs below, a loop each. They are the smallest thing that can be timed and they flatter whoever
            wrote the loop's one library call; never quote them without the two tables under them.
  quiet     the same four with no collection on either side, which leaves the library's code and the allocator's: iyi's
            collector is told `IyiMark.auto = false`, and libgc reads `GC_DONT_GC`. The iyi program checks that nothing was
            collected. (Until December 2026 this column set `GC_DONT_GC` for iyi's program too, which has not linked libgc
            since 0.3.0: its collector ran, and Crystal's did not.)
  plb2      nqueen, matmul, sudoku and bedcov of attractivechaos/plb2 with the iyi ports of iyi-benchmarks: code, and hardly
            any library
  metric    the 26 programs of github.com/sdogruyol/iyi-metric, a port of kostya/crystal-metric: trees, JSON, base64,
            regular expressions, big numbers, strings

The sides take turns within a round, one round is not counted, and every program has to print what the others print. The
wall time is the best of the runs, with processor time beside it, because a collector that works on another core costs that
core. A ratio is a side's best over Crystal's best; under 1.00 the side is ahead. Run it on a quiet machine: the load is
printed, and seconds are a machine.
"""

import argparse
import json
import math
import os
import pathlib
import platform
import re
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib

# Each program is one workload, written so that both libraries can run it. What they may use is the intersection: iyi's
# library is the smaller of the two, so every line here is in both.
PROGRAMS = {
    "arithmetic": """
      total = 0_i64
      i = 0
      while i < 60_000_000
        total = total + (i % 7).to_i64
        i = i + 1
      end
      puts total
    """,
    "array append and read": """
      items = [] of Int32
      i = 0
      while i < 8_000_000
        items << i
        i = i + 1
      end
      sum = 0_i64
      index = 0
      while index < items.size
        sum = sum + items[index].to_i64
        index = index + 1
      end
      puts sum
    """,
    "hash insert and read": """
      counts = {} of Int32 => Int32
      i = 0
      while i < 1_500_000
        counts[i] = i
        i = i + 1
      end
      sum = 0_i64
      key = 0
      while key < 1_500_000
        sum = sum + counts[key].to_i64
        key = key + 1
      end
      puts sum
    """,
    "string building": """
      text = ""
      i = 0
      while i < 40_000
        text = text + "x"
        i = i + 1
      end
      puts text.size
    """,
}

# One benchmark's line of the metric programs, in either language: `Fasta: ok in 0.958s, award 1.0`.
METRIC_LINE = re.compile(r"^(\w+): (ok|err)\b.* in ([\d.]+)s, award", re.M)


class Bench:
    def __init__(self, options, compilers, work):
        self.options, self.compilers, self.work = options, compilers, work
        self.env = {key: value for key, value in os.environ.items() if not key.startswith(("IYI_", "CRYSTAL_"))}
        self.figures = []

    def build(self, side, mode, sources, output, where):
        """Builds *sources* ({language: file}) as *side* does; False when there is no program for it."""
        release = ["--release"] if mode == "release" else []
        if side == "go":
            # Go has one kind of build. It stands beside both.
            command, source = [self.options.go, "build", "-o", str(output)], sources.get("go")
        elif side == "crystal":
            command, source = [self.options.crystal, "build", *release, "-o", str(output)], sources.get("cr")
        else:
            command, source = [str(self.compilers[side]), "build", *release, "-o", str(output)], sources.get("iyi")
        if source is None:
            return False
        ran = subprocess.run([*command, str(source)], cwd=where, capture_output=True, text=True, env=dict(
            self.env, IYI_CACHE_DIR=str(self.work / f"cache-{side}"), CRYSTAL_CACHE_DIR=str(self.work / "cache-crystal"),
            GOCACHE=str(self.work / "gocache"), GOFLAGS="-mod=mod"))
        if ran.returncode != 0:
            sys.exit(f"{side} did not build {source} ({mode}):\n{(ran.stdout + ran.stderr)[-1500:]}")
        return True

    def run(self, program, where, *arguments, may_fail=False, env=None):
        """(wall seconds, processor seconds, peak KB, what it printed) of one run."""
        with tempfile.TemporaryFile() as said:
            start = time.perf_counter()
            child = subprocess.Popen([str(program), *arguments], cwd=where, stdout=said, stderr=subprocess.STDOUT, env=dict(self.env, **(env or {})))
            _, status, used = os.wait4(child.pid, 0)
            wall = time.perf_counter() - start
            child.returncode = os.waitstatus_to_exitcode(status)
            said.seek(0)
            text = said.read().decode("utf-8", "replace")
        if child.returncode != 0 and not may_fail:
            sys.exit(f"{program} ended {child.returncode}:\n{text[-800:]}")
        return wall, used.ru_utime + used.ru_stime, used.ru_maxrss // (1024 if sys.platform == "darwin" else 1), text

    def rounds(self, sides, runs):
        """{side: [run...]} for sides given as {name: function}, taking turns, after one round that does not count."""
        took = {name: [] for name in sides}
        for number in range(runs + 1):
            for name, once in sides.items():
                result = once()
                if number:
                    took[name].append(result)
        return took

    def head(self, title, mode, go=False):
        names = [*self.compilers, "crystal", *(["go"] if go and self.options.go else [])]
        print(f"\n{title}, {'--release' if mode == 'release' else 'no flags'}; {load()}")
        print(f"  {'':24}" + "".join(f"{name:>20}" for name in names) + "".join(f"{name + ' /cr':>14}" for name in names if name != "crystal"))
        print(f"  {'':24}" + "".join(f"{'wall s   cpu s':>20}" for _ in names), flush=True)
        return names

    def row(self, table, mode, label, best, names):
        """*best*: {side: (wall, cpu)}; a side with no program has none."""
        line = f"  {label:24}"
        for name in names:
            wall, cpu = best.get(name, (None, None))
            line += (f"{wall:>12.3f}" if wall is not None else f"{'-':>12}") + (f"{cpu:>8.3f}" if cpu is not None else f"{'-':>8}")
        for name in names:
            if name != "crystal":
                line += f"{best[name][0] / best['crystal'][0]:>13.2f}x" if name in best else f"{'-':>14}"
        print(line, flush=True)
        for name, (wall, cpu) in best.items():
            self.figures.append({"table": table, "mode": mode, "row": label, "side": name, "wall": wall, "cpu": cpu})

    def means(self, table, mode, names):
        """The geometric mean of the ratios to Crystal, wall and processor time."""
        rows = {}
        for figure in self.figures:
            if (figure["table"], figure["mode"]) == (table, mode) and figure["row"] != "total":
                rows.setdefault(figure["row"], {})[figure["side"]] = figure
        line = f"  {'geometric mean':24}"
        for name in names:
            if name == "crystal":
                continue
            pairs = [(row[name], row["crystal"]) for row in rows.values() if name in row]
            mean = {key: math.exp(sum(math.log(max(a[key], 1e-4) / max(b[key], 1e-4)) for a, b in pairs) / len(pairs)) for key in ("wall", "cpu") if all(a[key] is not None for a, _ in pairs)} if pairs else {}
            line += f"   {name} " + ", ".join(f"{value:.2f}x {key}" for key, value in mean.items()) if mean else ""
            if mean:
                self.figures.append({"table": table, "mode": mode, "row": "geometric mean", "side": name, **mean})
        print(line, flush=True)

    @staticmethod
    def best(runs):
        return min(run[0] for run in runs), min(run[1] for run in runs)

    def small(self, mode, quiet=False):
        table = "quiet" if quiet else "small"
        names = self.head("four loops, no collection on either side" if quiet else "four loops", mode)
        for title, body in PROGRAMS.items():
            where = self.work / f"{table}-{mode}-{title.replace(' ', '-')}"
            where.mkdir()
            text = "\n".join(line[6:] if line.startswith("      ") else line for line in body.strip("\n").split("\n")) + "\n"
            before, after = "", ""
            if quiet:
                before = "IyiMark.auto = false\n"
                after = 'raise "the collector ran" unless IyiMark.collections == 0_u64\n'
            (where / "p.iyi").write_text("module bench\n\n" + before + text + after)
            (where / "p.cr").write_text(text)
            sides = {}
            for name in names:
                self.build(name, mode, {"iyi": where / "p.iyi", "cr": where / "p.cr"}, where / name, where)
                env = {"GC_DONT_GC": "1"} if quiet and name == "crystal" else None
                sides[name] = lambda program=where / name, env=env: self.run(program, where, env=env)
            took = self.rounds(sides, self.options.runs)
            answers = {name: runs[-1][3] for name, runs in took.items()}
            if len(set(answers.values())) != 1:
                sys.exit(f"{title}: not one program, they printed {answers}")
            self.row(table, mode, title, {name: self.best(runs) for name, runs in took.items()}, names)
        self.means(table, mode, names)

    def quiet(self, mode):
        self.small(mode, quiet=True)

    def plb2(self, mode):
        root = pathlib.Path(self.options.plb2).resolve()
        suite = tomllib.loads((root / "suite.toml").read_text())
        names = self.head("plb2", mode, go=True)
        for title in suite:
            where = self.work / f"plb2-{mode}-{title}"
            shutil.copytree(root / title, where)
            sources = {kind: where / f"{title}.{kind}" for kind in ("iyi", "cr", "go") if (where / f"{title}.{kind}").exists()}
            sides = {name: (lambda program=where / f"{name}.out": self.run(program, where)) for name in names if self.build(name, mode, sources, where / f"{name}.out", where)}
            took = self.rounds(sides, self.options.runs)
            # Each language prints a grid or a float its own way: the digits agree, a float's to nine places.
            answers = {name: self.answer(suite[title]["check"], runs[-1][3]) for name, runs in took.items()}
            if len(set(answers.values())) != 1:
                sys.exit(f"{title}: not one program, they printed {answers}")
            self.row("plb2", mode, title, {name: self.best(runs) for name, runs in took.items()}, names)
        self.means("plb2", mode, names)

    @staticmethod
    def answer(check, text):
        if check == "float":
            return f"{float(text):.8e}"
        return re.sub(r"\D", "", text) if check == "digits-sha256" else text.strip()

    def metric(self, mode):
        port = pathlib.Path(self.options.metric).resolve()
        asked = [self.options.metric_programs] if self.options.metric_programs else []
        names = self.head("the 26 programs of iyi-metric", mode)
        sides, sizes = {}, {}
        for name in names:
            where = self.work / f"metric-{mode}-{name}"
            where.mkdir()
            if name == "crystal":
                shutil.copy(self.options.metric_cr, where / "metric.cr")
            else:
                shutil.copy(port / "metric.iyi", where)
                shutil.copy(port / "iyi.mod", where)
            # A build with no flags reads a release run's times from here, for a column this does not print.
            (where / "results.js").write_text(json.dumps({one: 1.0 for one in re.findall(r"^class (\w+)", (port / "metric.iyi").read_text(), re.M)}))
            self.build(name, mode, {"iyi": where / "metric.iyi", "cr": where / "metric.cr"}, where / "program", where)
            sizes[name] = (where / "program").stat().st_size
            # It ends 1 for the four expected values that are stale in the original too; what counts is that all say the same.
            sides[name] = lambda where=where: self.run(where / "program", where, *asked, may_fail=True)
        took = self.rounds(sides, self.options.metric_runs)
        lines = {name: [{one: (said, float(seconds)) for one, said, seconds in METRIC_LINE.findall(run[3])} for run in runs] for name, runs in took.items()}
        said = {name: {one: verdict for one, (verdict, _) in runs[-1].items()} for name, runs in lines.items()}
        count = asked[0].count(",") + 1 if asked else 26
        if any(one != said["crystal"] or len(one) != count for one in said.values()):
            sys.exit(f"metric: not the same {count} verdicts: { {name: len(one) for name, one in said.items()} } {said}")
        for one in said["crystal"]:
            # A program of the 26 has a wall time of its own and no processor time: that is the process's, in the total.
            self.row("metric", mode, one, {name: (min(run[one][1] for run in runs), None) for name, runs in lines.items()}, names)
        self.row("metric", mode, "total", {name: self.best(runs) for name, runs in took.items()}, names)
        self.means("metric", mode, names)
        for name in names:
            peak = min(run[2] for run in took[name])
            print(f"  {name}: peak {peak // 1024} MB, the program {sizes[name] // 1000} KB")
            self.figures.append({"table": "metric", "mode": mode, "row": "peak and size", "side": name, "peak_kb": peak, "bytes": sizes[name]})


def load():
    return f"load {os.getloadavg()[0]:.1f}"


def main():
    tables = ["small", "quiet", "plb2", "metric"]
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("compilers", nargs="+", metavar="NAME=COMPILER")
    parser.add_argument("--crystal", default="crystal")
    parser.add_argument("--go")
    parser.add_argument("--plb2", metavar="DIR")
    parser.add_argument("--metric", metavar="DIR")
    parser.add_argument("--metric-cr", metavar="FILE")
    parser.add_argument("--metric-programs", metavar="NAME,NAME", help="these of the 26 alone, for a trial")
    parser.add_argument("--modes", default="release,plain")
    parser.add_argument("--only", default=",".join(tables))
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--metric-runs", type=int, default=3)
    parser.add_argument("--json")
    options = parser.parse_args()
    chosen = options.only.split(",")
    if set(chosen) - set(tables) or set(options.modes.split(",")) - {"release", "plain"}:
        parser.error(f"--only takes {', '.join(tables)}; --modes takes release, plain")
    if "plb2" in chosen and not options.plb2 or "metric" in chosen and not (options.metric and options.metric_cr):
        parser.error("plb2 needs --plb2; metric needs --metric and --metric-cr")

    model = next((line.split(":")[1].strip() for line in open("/proc/cpuinfo") if line.startswith("model name")), "") if os.path.exists("/proc/cpuinfo") else platform.processor()
    print(f"machine: {model}, {os.cpu_count()} threads, {platform.system()} {platform.release()}; {load()}")
    compilers = {}
    for given in options.compilers:
        name, _, path = given.partition("=")
        compiler = pathlib.Path(path).expanduser().resolve()
        if not path or name in ("crystal", "go") or not compiler.exists():
            parser.error(f"NAME=COMPILER, not {given!r}")
        compilers[name] = compiler
    for name, command in {**{name: [str(path), "--version"] for name, path in compilers.items()}, "crystal": [options.crystal, "--version"], **({"go": [options.go, "version"]} if options.go else {})}.items():
        said = subprocess.run(command, capture_output=True, text=True).stdout
        if "not built in release mode" in said:
            sys.exit(f"{name} is no release build")
        print(f"{name}: {' '.join(said.split(chr(10))[:3]).strip()}")

    with tempfile.TemporaryDirectory(prefix="iyi-runtime-") as work:
        bench = Bench(options, compilers, pathlib.Path(work))
        for mode in options.modes.split(","):
            for table in chosen:
                getattr(bench, table)(mode)
                if options.json:
                    with open(options.json, "w") as out:
                        json.dump(bench.figures, out, indent=1)
    print(f"\nat the end: {load()}")


if __name__ == "__main__":
    main()
