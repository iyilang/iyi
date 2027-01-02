#!/usr/bin/env python3
"""What `iyi test --cached` of the port answers from a receipt, and what it runs again (command/receipts, lower/run_effects).

  selfhost_receipts.py --port DIR --work DIR [--only NAME]...

DIR is an install: DIR/bin/iyi and DIR/share/iyi/src. RUNS holds, for each thing a test can be told that no record holds, a test
that is told it: it must run each time, and the reason must name what it is. KEPT holds tests that ask nothing of the kind.
Then one test's inputs are changed one at a time: it must run, and say which. A wrong pass is what each of them would be.
"""
import argparse
import json
import os
import shutil
import subprocess
import sys

WINDOWS = os.name == "nt"
EXE = ".exe" if WINDOWS else ""
READS = "import std/file::{File}\n"
CLOCK = "import std/time::{Time}\n"
# name: (what the reason holds, the test)
RUNS = {
    "clock": ("clock", CLOCK + "puts Time.monotonic\n"),
    "timer": ("timer", "sleep(1)\n"),
    "entropy": ("entropy", "import std/random::{Random}\nputs Random.rand(3)\n"),
    "file_read": ("file_read", READS + 'puts File.read("data.txt")\n'),
    "file_stat": ("file_stat", READS + 'puts File.file?("data.txt")\n'),
    "file_write": ("file_", READS + 'File.write("made.txt", "x")\n'),
    "dir_list": ("dir_list", 'import std/dir::{Dir}\nputs Dir.children(".").size\n'),
    "a directory that is opened": ("dir_stream", 'import std/dir::{Dir}\nDir.new(".").close\n'),
    "a directory that is entered": ("file_stat", 'import std/dir::{Dir}\nDir.cd(".")\n'),
    "whether a file runs": ("file_stat", 'import std/file::{File}\nputs File.executable?("data.txt")\n'),
    "network": ("network", 'import std/socket::{IyiSocket}\nputs IyiSocket.listen("127.0.0.1", 0).is_a?(IyiSocket)\n'),
    "process": ("process", "import std/process::{Process}\nputs Process.pid\n"),
    "signal": ("signal", "import std/signal::{Signal}\nSignal.ignore(Signal::INT)\n"),
    "host": ("host", "import std/system::{System}\nputs System.hostname.size\n"),
    "runtime_timing": ("runtime_timing", "import std/gc::{GC}\nputs GC.stats.inspect.size\n"),
    "a hash's seed": ("entropy", 'puts "abc".hash\n'),
    "a hash of a table": ("entropy", 'puts({"a" => 1}.hash)\n'),
    "an address": ("an address", "class A\nend\nputs A.new.object_id\n"),
    "an object's hash": ("an object's address", "class A\nend\nputs A.new.hash\n"),
    "a C function": ("C's abs", '@[Unsafe("asks C")]\nmodule c_test\n\nlib LibOwn\n  fun abs(n : Int32) : Int32\nend\nputs LibOwn.abs(-1)\n'),
    "an instruction": ("asm", '@[Unsafe("an instruction")]\nmodule asm_test\n\nasm("nop" :::: "volatile")\n'),
    "through a proc": ("clock", CLOCK + "ask = -> { Time.monotonic }\nputs ask.call\n"),
    "through a method's proc": ("clock", CLOCK + "def ask : Int32\n  puts Time.monotonic\n  1\nend\nheld = ->ask\nputs held.call\n"),
    "through a dispatch": ("clock", CLOCK + "trait Asks\n  abstract def ask : Int32\nend\nclass Still\nend\nimpl Asks for Still\n  def ask : Int32\n    1\n  end\nend\n"
                           "class Told\nend\nimpl Asks for Told\n  def ask : Int32\n    puts Time.monotonic\n    2\n  end\nend\n"
                           "all = [] of Asks\nall << Still.new\nall << Told.new\nall.each { |one| puts one.ask }\n"),
    "in a constant": ("clock", CLOCK + "BEGAN = Time.monotonic\nputs BEGAN\n"),
    "in a class variable": ("clock", CLOCK + "class Held\n  @@at : String = Time.monotonic.to_s\n  def self.at : String\n    @@at\n  end\nend\nputs Held.at\n"),
    "in a named case": ("clock", CLOCK + 'test "asks" { puts Time.monotonic }\n'),
    "in a caught panic": ("clock", CLOCK + 'assert_panics { puts Time.monotonic; raise "x" }\n'),
    "in a property": ("clock", CLOCK + 'import std/property::{for_all, Gen}\nfor_all("told", Gen.bool, cases: 1) { |b| puts Time.monotonic }\n'),
    "in a property's generator": ("clock", CLOCK + 'import std/property::{for_all, Gen}\nfor_all("told", Gen.bool.map { |b| Time.monotonic.to_s }, cases: 1) { |b| puts b }\n'),
    "in a default argument": ("clock", CLOCK + "def told(at : String = Time.monotonic.to_s) : Nil\n  puts at\nend\ntold\n"),
    "in a key's hash": ("clock", CLOCK + "struct Key\n  def initialize(@n : Int32)\n  end\n  def hash : Int32\n    puts Time.monotonic\n    1\n  end\nend\nputs({Key.new(1) => 1}.size)\n"),
    "in an equality": ("clock", CLOCK + "struct Same\n  def initialize(@n : Int32)\n  end\n  def ==(other : Same) : Bool\n    puts Time.monotonic\n    true\n  end\nend\nassert_eq(Same.new(1), Same.new(2))\n"),
    "a task's order": ("concurrency.iyi", "group do |g|\n  g.spawn { puts 1 }\nend\n"),
    "a program a macro ran": ("the build ran a program", 'puts {{ run("./gen").stringify }}\n'),
}
KEPT = {
    "text and tables": 'puts "a,b".split(",").join("-"), {"a" => 1}["a"], { {1, "b"} => 2 }.size, 10_i128, 1.0 / 3\n',
    "objects as keys": "class A\nend\na = A.new\nputs({a => 1}[a])\n",
    "named cases": 'test "adds" { assert_eq(1 + 1, 2) }\ntest "panics" { assert_panics { raise "x" } }\ntest "not now", skip: "later" { raise "x" }\n',
    "a property": 'import std/property::{for_all, Gen}\nfor_all("holds", Gen.array(Gen.int32)) { |xs| assert_eq(xs.reversed.reversed, xs) }\n',
    "a budget": 'import std/budget::{assert_max_allocs}\ntest("adds") { assert_max_allocs(0) { 1 + 2 } }\n',
    "the environment": 'puts Program.env("RECEIPT_WORD")\n',
    "standard input": "puts read_input.size\n",
    "an import": "import lib/greet::{greet}\n\nputs greet\n",
    "a clock that is not asked": CLOCK + "def never : Nil\n  puts Time.monotonic\nend\nputs 1\n",
}


class Checks:
    def __init__(self, options):
        self.only = options.only
        self.bad = 0
        self.ran = 0
        # The names asked after: one check may be asked several times.
        self.seen = set()
        self.dir = os.path.join(os.path.abspath(options.work), "receipts")
        shutil.rmtree(self.dir, ignore_errors=True)
        self.project = os.path.join(self.dir, "p")
        os.makedirs(os.path.join(self.project, "lib_of", "lib"))
        self.iyi = os.path.join(os.path.abspath(options.port), "bin", "iyi" + EXE)
        self.env = dict(os.environ, IYI_CACHE_DIR=os.path.join(self.dir, "cache"))
        for name in ("IYI_PATH", "IYI_OPTS", "RECEIPT_WORD"):
            self.env.pop(name, None)
        self.write("data.txt", "data\n")
        self.write("gen.iyi", 'puts "1"\n')
        self.write("lib/greet.iyi", 'module lib/greet\n\npub def greet : String\n  "hello"\nend\n')

    def write(self, name, text):
        path = os.path.join(self.project, name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", newline="\n") as out:
            out.write(text)

    def cached(self, *files, flags=("--cached",), **env):
        """Each file's line of --explain, by its name, and the status."""
        ran = subprocess.run([self.iyi, "test", *flags, "--explain", *files], cwd=self.project, env=dict(self.env, **env), capture_output=True, timeout=600)
        said = {}
        for line in ran.stdout.decode().splitlines():
            name, colon, rest = line.replace("\\", "/").partition(": ")
            if colon and name not in said:
                said[name] = rest
        return ran.returncode, said, ran.stdout.decode() + ran.stderr.decode()

    def check(self, name, holds, seen):
        if self.only and name not in self.only:
            return
        self.ran += 1
        self.seen.add(name)
        if not holds:
            self.bad += 1
            print(f"  FAILED: {name}: {seen}")

    def wanted(self, name):
        return not self.only or name in self.only


HIT = "hit from local (inputs unchanged)"


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("--port", required=True)
    parser.add_argument("--work", required=True)
    parser.add_argument("--only", action="append", default=[])
    checks = Checks(parser.parse_args())

    names = {}
    for at, (name, held) in enumerate(list(RUNS.items()) + list(KEPT.items())):
        if checks.wanted(name):
            names[name] = f"t{at}_test.iyi"
            text = held[1] if name in RUNS else held
            checks.write(names[name], text.replace("module c_test", f"module t{at}_test").replace("module asm_test", f"module t{at}_test"))
    if names:
        first = checks.cached(*names.values())
        again = checks.cached(*names.values())
    for name, file in names.items():
        if name in RUNS:
            holds = all(told.get(file, "").startswith("miss: ") and RUNS[name][0] in told[file] for told in (first[1], again[1]))
            checks.check(name, holds, [told.get(file) for told in (first[1], again[1])] or first[2])
        else:
            checks.check(name, first[1].get(file) == "miss: fresh run" and again[1].get(file) == HIT, [first[1].get(file), again[1].get(file)])

    # One test, passed and kept; then what it is built from, one thing at a time. What was changed is put back.
    test = "kept_test.iyi"
    text = 'import lib/greet::{greet}\n\nputs greet, {{ env("RECEIPT_WORD") || "" }}, {{ read_file("' + "data.txt" + '") }}\nexit(1) if greet == "bad"\n'
    greet = 'module lib/greet\n\npub def greet : String\n  "hello"\nend\n'

    def settled():
        checks.write(test, text)
        checks.write("lib/greet.iyi", greet)
        checks.write("data.txt", "data\n")
        checks.cached(test)
        return checks.cached(test)[1].get(test) == HIT

    def changed(name, reason, change, **asked):
        if not checks.wanted(name):
            return
        kept = settled()
        change()
        status, told, whole = checks.cached(test, **asked)
        checks.check(name, kept and told.get(test, "").startswith("miss: ") and reason in told[test], (kept, status, whole))

    changed("the test is edited", f"{test} changed", lambda: checks.write(test, text + "puts 1\n"))
    changed("an import is edited", "greet.iyi changed", lambda: checks.write("lib/greet.iyi", greet.replace("hello", "good day")))
    changed("a file a macro read is edited", "data.txt changed", lambda: checks.write("data.txt", "other\n"))
    changed("the environment is another", "the environment changed", lambda: None, RECEIPT_WORD="other")
    changed("the timeout is another", "the timeout changed", lambda: None, flags=("--cached", "--timeout", "7"))
    changed("asked for a fresh run", "fresh run", lambda: None, flags=("--fresh",))

    name = "a pass is forgotten when the test fails"
    if checks.wanted(name):
        kept = settled()
        checks.write("lib/greet.iyi", greet.replace("hello", "bad"))
        failed = checks.cached(test)
        checks.write("lib/greet.iyi", greet)
        told = checks.cached(test)
        checks.check(name, kept and failed[0] == 1 and told[1].get(test) == "miss: fresh run", (kept, failed, told))

    name = "a damaged receipt answers for nothing"
    if checks.wanted(name):
        kept = settled()
        receipts = os.path.join(checks.dir, "cache", "test-receipts")
        for entry in os.listdir(receipts):
            path = os.path.join(receipts, entry)
            with open(path, "rb") as held:
                data = held.read()
            with open(path, "wb") as out:
                out.write(data[: len(data) // 2])
        told = checks.cached(test)
        checks.check(name, kept and told[1].get(test) == "miss: the receipt is damaged", (kept, told))

    name = "a --no-cached run neither reads nor writes one"
    if checks.wanted(name):
        shutil.rmtree(os.path.join(checks.dir, "cache", "test-receipts"), ignore_errors=True)
        subprocess.run([checks.iyi, "test", "--no-cached", test], cwd=checks.project, env=checks.env, capture_output=True)
        checks.check(name, not os.path.exists(os.path.join(checks.dir, "cache", "test-receipts")), "a receipt was written")

    # A plain run keeps what passed and answers from it (Windows keeps none by default).
    name = "a plain run answers from what the run before it kept"
    if checks.wanted(name) and not WINDOWS:
        shutil.rmtree(os.path.join(checks.dir, "cache", "test-receipts"), ignore_errors=True)
        checks.cached(test, flags=())
        again = subprocess.run([checks.iyi, "test", test], cwd=checks.project, env=checks.env, capture_output=True)
        checks.check(name, again.returncode == 0 and "from receipts" in again.stdout.decode(), again.stdout.decode())

    # A JSON report answered from a receipt names the same cases the run did (Windows keeps none by default).
    name = "a receipt answers with the named cases of its run"
    if checks.wanted(name) and not WINDOWS:
        shutil.rmtree(os.path.join(checks.dir, "cache", "test-receipts"), ignore_errors=True)
        named = "named_test.iyi"
        checks.write(named, KEPT["named cases"])
        told = [subprocess.run([checks.iyi, "test", "--json", named], cwd=checks.project, env=checks.env, capture_output=True) for _ in range(2)]
        try:
            ran, answered = [json.loads(one.stdout)["tests"][0] for one in told]
            holds = not ran["cached"] and answered["cached"] and len(ran["cases"]) == 3 and answered["cases"] == ran["cases"]
        except (ValueError, KeyError, IndexError):
            holds = False
        checks.check(name, holds, [one.stdout.decode() + one.stderr.decode() for one in told])

    # A cache that cannot be written leaves a plain run plain: it says and ends as a --no-cached one, whether the build
    # there works or not, and makes no directory.
    name = "a plain run does without a cache it cannot write"
    if checks.wanted(name) and not WINDOWS:
        checks.write("uncached_test.iyi", "puts 1\n")
        with open(os.path.join(checks.project, "a_file"), "w"):
            pass
        sealed = os.path.join(checks.dir, "sealed")
        os.makedirs(os.path.join(sealed, "there"), exist_ok=True)
        os.chmod(os.path.join(sealed, "there"), 0o500)
        os.chmod(sealed, 0o500)
        unset = {key: value for key, value in checks.env.items() if key not in ("IYI_CACHE_DIR", "CRYSTAL_CACHE_DIR", "XDG_CACHE_HOME", "HOME")}
        # The cache takes a build, and where its receipts go is a file, or may only be read.
        taken, shut = os.path.join(checks.dir, "taken"), os.path.join(checks.dir, "shut")
        os.makedirs(taken, exist_ok=True)
        with open(os.path.join(taken, "test-receipts"), "w"):
            pass
        os.makedirs(os.path.join(shut, "test-receipts"), exist_ok=True)
        os.chmod(os.path.join(shut, "test-receipts"), 0o500)
        asked = [("blank", dict(unset, IYI_CACHE_DIR=""), checks.project), ("spaces", dict(unset, IYI_CACHE_DIR="  "), checks.project),
                 ("test-receipts a file", dict(unset, IYI_CACHE_DIR=taken), checks.project),
                 ("test-receipts read-only", dict(unset, IYI_CACHE_DIR=shut), checks.project),
                 ("a file", dict(unset, IYI_CACHE_DIR="a_file"), checks.project),
                 ("under a read-only one", dict(unset, IYI_CACHE_DIR=os.path.join(sealed, "cc")), checks.project),
                 ("a read-only one", dict(unset, IYI_CACHE_DIR=os.path.join(sealed, "there")), checks.project),
                 ("no candidate", dict(unset, HOME=sealed), sealed)]
        # Root writes a read-only directory all the same, as a container's job runs: nothing is sealed to ask of.
        if os.geteuid() == 0:
            asked = [one for one in asked if one[0] not in ("under a read-only one", "a read-only one", "no candidate")]
        try:
            for label, env, cwd in asked:
                plain, off = [subprocess.run([checks.iyi, "test", *flags, os.path.join(checks.project, "uncached_test.iyi")], cwd=cwd, env=env, capture_output=True, timeout=600)
                              for flags in ((), ("--no-cached",))]
                made = [path for path in (os.path.join(cwd, "  "), os.path.join(sealed, "cc"), os.path.join(sealed, ".cache")) if os.path.exists(path)]
                same = (plain.returncode, plain.stdout, plain.stderr) == (off.returncode, off.stdout, off.stderr)
                checks.check(name, same and not made, (label, made, [one.stdout.decode() + one.stderr.decode() for one in (plain, off)]))
        finally:
            os.chmod(sealed, 0o700)
            os.chmod(os.path.join(sealed, "there"), 0o700)
            os.chmod(os.path.join(shut, "test-receipts"), 0o700)

    # The MCP `test` tool says which it was asked: `"cached": false` runs the test whatever a receipt holds.
    name = "the MCP test tool runs a test asked not to be cached"
    if checks.wanted(name):
        kept = settled()
        asked = "".join(json.dumps({"id": at, "method": "tools/call", "params": {"name": "test", "arguments": {"path": test, "cached": cached}}}) + "\n" for at, cached in enumerate((True, False)))
        ran = subprocess.run([checks.iyi, "mcp"], input=asked.encode(), cwd=checks.project, env=checks.env, capture_output=True, timeout=600)
        try:
            told = [json.loads(json.loads(line)["result"]["content"][0]["text"])["tests"][0].get("cached", False) for line in ran.stdout.decode().splitlines()]
        except (ValueError, KeyError, IndexError):
            told = []
        checks.check(name, kept and told == [True, False], (kept, told, ran.stdout.decode() + ran.stderr.decode()))

    print(f"  {checks.ran - checks.bad} of {checks.ran} receipt checks hold")
    unknown = set(checks.only) - checks.seen
    if unknown:
        print("  FAILED: a check of --only is not there")
    return 1 if checks.bad or unknown else 0


if __name__ == "__main__":
    sys.exit(main())
