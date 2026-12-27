#!/usr/bin/env python3
"""What iyi answers a command line that 0.22.0 took and 0.23.0 does not (command/removed.iyi, command/execute.iyi).

  selfhost_removed.py --port DIR --work DIR [--only NAME]...

DIR is an install: DIR/bin/iyi and DIR/share/iyi/src. Each line ends with 1 and one sentence on standard error, which names
what was asked and what to use now, writes no file and runs nothing. Every check has a name; --only runs those.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys

EXE = ".exe" if os.name == "nt" else ""
LAST = "iyi 0.22.0 is the last release that has it"
COLLECTOR = "was removed in 0.23.0: a program's heap is iyi's own collector. " + LAST
RULES = "was removed in 0.23.0: a program is typed by one set of rules. " + LAST
LIBRARY = "was removed in 0.23.0: a program is built with iyi's own library. " + LAST
OBJECT = "was removed in 0.23.0, with LLVM: `--emit obj` writes the object, and `objdump -d` prints its instructions"
SOURCE = "is no .iyi file, and iyi builds no other since 0.23.0. iyi 0.22.0 is the last release that builds Crystal's sources"
BIND = "was removed in 0.23.0, with the building of Crystal's sources: " + LAST
MIGRATE = "`iyi migrate` was removed in 0.23.0, with Crystal's library, which the modules it wrote were built with: " + LAST
DAEMON = "`iyi daemon` was removed in 0.23.0: `iyi build` compiles without one"
DEBUG = "iyi does not write the variables and types --debug asks for {}: a build without it has the lines a breakpoint and a backtrace need"

REFUSED = [
    ("bind", f"`iyi bind` {BIND}"),
    ("bind --help", f"`iyi bind` {BIND}"),
    ("help bind", f"`iyi bind` {BIND}"),
    ("tool bind -e App a.iyi", f"`iyi tool bind` {BIND}"),
    ("migrate --out x src", MIGRATE),
    ("daemon", DAEMON),
    ("daemon build a.iyi", DAEMON),
    ("help daemon", DAEMON),
    ("build a.cr", f"a.cr {SOURCE}"),
    ("run a.cr", f"a.cr {SOURCE}"),
    ("a.cr", f"a.cr {SOURCE}"),
    ("check a.cr", f"a.cr {SOURCE}"),
    ("vet a.cr", f"a.cr {SOURCE}"),
    ("run --stdin-filename s.cr", f"s.cr {SOURCE}"),
    ("build --crystal a.iyi", f"--crystal {LIBRARY}"),
    ("check --crystal a.iyi", f"--crystal {LIBRARY}"),
    ("run --prelude prelude a.iyi", f"--prelude prelude {LIBRARY}"),
    ("build --emit asm a.iyi", f"--emit asm {OBJECT}"),
    ("build --emit obj,llvm-ir a.iyi", f"--emit llvm-ir {OBJECT}"),
    ("run --emit llvm_bc a.iyi", f"--emit llvm_bc {OBJECT}"),
    ("build --ll a.iyi", f"--ll {OBJECT}"),
    ("build --x86-asm-syntax intel a.iyi", f"--x86-asm-syntax {OBJECT}"),
    ("build --iyi-keep App a.iyi", f"--iyi-keep was removed in 0.23.0, with `iyi bind`: {LAST}"),
    ("tool hierarchy --emit-bind d a.iyi", f"--emit-bind was removed in 0.23.0, with `iyi bind`: {LAST}"),
    ("build --mcmodel=large a.iyi", f"--mcmodel was removed in 0.23.0: code is written for the small model. {LAST}"),
    ("build -Dgc_none a.iyi", f"-Dgc_none {COLLECTOR}"),
    ("run -D gc_boehm a.iyi", f"-Dgc_boehm {COLLECTOR}"),
    ("check -Dheap_partitions a.iyi", f"-Dheap_partitions {COLLECTOR}"),
    ("tool hierarchy -Dgc_none a.iyi", f"-Dgc_none {COLLECTOR}"),
    ("build -Dno_number_autocast a.iyi", f"-Dno_number_autocast {RULES}"),
    ("build -Dpreview_overload_order a.iyi", f"-Dpreview_overload_order {RULES}"),
    ("build --cross-compile --target x86_64-windows-msvc -Dpreempt_check_accessor a.iyi", f"-Dpreempt_check_accessor was removed on Windows in 0.23.0: {LAST}"),
    ("build --debug --release a.iyi", DEBUG.format("for Windows" if EXE else "of an optimized program (-O, --release)")),
    ("run -d -O 1 a.iyi", DEBUG.format("for Windows" if EXE else "of an optimized program (-O, --release)")),
    # Of no release: a word this compiler does not know.
    ("build --stale-key f a.iyi", "Invalid option: --stale-key"),
    ("test --list-imports", "test: unknown flag --list-imports"),
]
if EXE:
    REFUSED.append(("build --debug a.iyi", DEBUG.format("for Windows")))
# Targets 0.22.0 built for, and one it did not.
TARGETS = [("x86_64-apple-darwin", True), ("x86_64-windows-gnu", True), ("aarch64-linux-android", True), ("x86_64-freebsd", False)]


class Checks:
    def __init__(self, options):
        self.options = options
        self.bad = 0
        self.ran = 0
        self.project = os.path.join(os.path.abspath(options.work), "removed")
        shutil.rmtree(self.project, ignore_errors=True)
        os.makedirs(os.path.join(self.project, "src"))
        install = os.path.abspath(options.port)
        self.iyi = os.path.join(install, "bin", "iyi" + EXE)
        self.env = {key: value for key, value in os.environ.items() if not key.startswith(("IYI_", "CRYSTAL_"))}
        self.env["IYI_CACHE_DIR"] = os.path.join(os.path.abspath(options.work), "removed-cache")
        for name in ("a.iyi", "a.cr", "a_test.iyi"):
            with open(os.path.join(self.project, name), "w") as out:
                out.write("puts 1\n")
        self.files = self.listing()

    def listing(self):
        return sorted(os.path.join(folder, name) for folder, _, names in os.walk(self.project) for name in names)

    def asked(self, argv, env={}):
        ran = subprocess.run([self.iyi] + argv, cwd=self.project, env=dict(self.env, **env), input=b"puts 1\n", capture_output=True, timeout=300)
        return ran.returncode, ran.stdout.decode().replace("\r\n", "\n"), ran.stderr.decode().replace("\r\n", "\n")

    def check(self, name, holds, seen=""):
        if self.options.only and name not in self.options.only:
            return
        self.ran += 1
        if not holds:
            self.bad += 1
            print(f"  FAILED: {name}: {seen}")

    def refused(self, line, sentence, env={}):
        name = " ".join([f"{key}={value}" for key, value in env.items()] + [line])
        if self.options.only and name not in self.options.only:
            return
        seen = self.asked(line.split(" "), env)
        self.check(name, seen == (1, "", f"Error: {sentence}\n") and self.listing() == self.files, (seen, sentence))


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--port", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--only", action="append", default=[])
    checks = Checks(parser.parse_args())

    for line, sentence in REFUSED:
        checks.refused(line, sentence)
    checks.refused("run a.iyi", f"--crystal {LIBRARY}", dict(IYI_OPTS="--crystal"))
    checks.refused("build a.iyi", f"-Dgc_none {COLLECTOR}", dict(IYI_OPTS="-Dgc_none"))
    seen = checks.asked(["check", "-f", "json", "-Dgc_none", "a.iyi"])
    try:
        frames = json.loads(seen[2])
    except ValueError:
        frames = None
    said = [{"file": "", "line": None, "column": None, "size": 0, "message": f"-Dgc_none {COLLECTOR}"}]
    checks.check("in JSON", seen[:2] == (1, "") and frames == said, seen)
    for target, before in TARGETS:
        seen = checks.asked(["build", "--cross-compile", "--target", target, "a.iyi"])
        last = ". iyi 0.22.0 is the last release that builds for that one\n"
        holds = seen[:2] == (1, "") and seen[2].startswith("Error: iyi does not build for ") and ": it builds for " in seen[2]
        checks.check(f"target {target}", holds and seen[2].endswith(last) == before and checks.listing() == checks.files, seen)
    seen = checks.asked(["test", "-Dgc_boehm", "a_test.iyi"])
    checks.check("a test built with a removed switch fails", seen[0] == 1 and f"-Dgc_boehm {COLLECTOR}" in seen[1] + seen[2], seen)
    help_text = checks.asked(["help"])[1] + checks.asked(["build", "--help"])[1] + checks.asked(["test", "--help"])[1] + checks.asked(["tool", "--help"])[1]
    named = [word for word in ("Crystal", "LLVM", "daemon", "migrate", "--ll", "--mcmodel", "--stale", "--import-index", "iyi-hosted", "bind ") if word in help_text]
    checks.check("help names none of it", not named, named)
    for line in ("run a.iyi", "run -Dgc_iyi a.iyi", "run --single-module a.iyi") + (() if EXE else ("run -Dpreempt_check_accessor a.iyi", "run -d a.iyi")):
        seen = checks.asked(line.split(" "))
        checks.check(f"stays: {line}", seen == (0, "1\n", ""), seen)

    print(f"  {checks.ran - checks.bad} of {checks.ran} checks of what was removed hold")
    unknown = checks.options.only and checks.ran != len(checks.options.only)
    if unknown:
        print("  FAILED: a check of --only is not there")
    return 1 if checks.bad or unknown else 0


if __name__ == "__main__":
    sys.exit(main())
