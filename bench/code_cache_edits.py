#!/usr/bin/env python3
"""Random edits of a program, each built over the machine code the builds before it left, and alone.

    code_cache_edits.py --iyi IYI [--iyi-path PATH] [--edits N] [--seed S] --work DIR [--damage P] [--library] [--other IYI]
                        [--cache DIR [--full]] [--record] [PROGRAM ...]

Every edit is made to one of the program's own files: a number, a string, a line of its own, a comment, two lines the
other way round, a line twice, a line gone, a parameter or a definition more, a field more or one of another type, an
import more, or a file as it was some edits ago. One that does not compile is taken back (both builds must refuse it).
Then

  warm   `build --force` over a cache directory that every edit shares, with the flags of its turn
  cold   the same without the kept code (IYI_DISABLE_CODE_CACHE=1), in the same place under the same name

must write the same bytes, every file of them. With --damage, the kept code is spoiled before one warm build in P: a byte
changed, its end cut off, emptied, or another program's put in its place. One in 25 edits is built by two compilers at once.
The variables a macro of the program asks for, and now and then a switch of the back end, change from one turn to the next.

  --library        the programs are built with a copy of the library, and one edit in 6 is made to a file of it
  --other IYI      one turn in 8 another compiler builds the program over the same cache first (--other-path: its library)
  --cache DIR      the shared cache directory; with --full a file system of its own, of some forty megabytes, which is filled
                   before one warm build in 4 to where the code finds little room or none: every build succeeds all the same
  --record         every turn is a --release build, and the warm one is a plain `build` over the output and the record its
                   last one left, which may write that one's files again (Compiler#output_memo); the memo and the output are
                   spoiled where the kept code is. At least one build has to be written again.
Prints the kinds of edits that were compared and how much was reused; the exit status is 1 when that is under half, and for a
build that differs, which stays in the work directory with its sources.
"""
import argparse
import collections
import os
import pathlib
import random
import re
import shutil
import subprocess
import sys

PROGRAMS = {
    "ledger": {
        "main.iyi": '''module app/main

import app/ledger::{Ledger, Kind, Entry}
import app/words::{Words}

# What the shop sells.
ledger = Ledger.new("main")
12.times do |i|
  ledger.add(Entry.new("item #{i}", i.to_f * 1.5, i % 3 == 0 ? Kind::Sold : Kind::Held))
end
puts ledger.total
puts ledger.report
puts ledger.names { |name| name.upcase }.join(", ")
words = Words(Int32).new
[3, 1, 2].each { |n| words.put(n, n * 7) }
puts words.sum
puts words.largest
found = nil
ledger.each { |entry| found = entry.name if entry.price > 4.0 }
puts found
''',
        "app/ledger.iyi": '''module app/ledger

pub enum Kind
  Held
  Sold
end

pub struct Entry
  getter name : String
  getter price : Float64
  getter kind : Kind

  def initialize(@name : String, @price : Float64, @kind : Kind)
  end

  def label : String
    "#{name}: #{price}"
  end
end

pub trait Report
  abstract def report : String
end

pub class Ledger
  getter title : String
  @entries : Array(Entry)

  def initialize(@title : String)
    @entries = [] of Entry
  end

  def add(entry : Entry) : Nil
    @entries << entry
    nil
  end

  # The price of all.
  def total : Float64
    sum = 0.0
    @entries.each { |entry| sum += entry.price }
    sum
  end

  def count(kind : Kind) : Int32
    seen = 0
    @entries.each do |entry|
      case entry.kind
      when Kind::Held
        seen += 1 if kind.held?
      when Kind::Sold
        seen += 1 if kind.sold?
      end
    end
    seen
  end

  def names(& : String -> String) : Array(String)
    @entries.map { |entry| yield entry.name }
  end

  def each(& : Entry -> Nil) : Nil
    @entries.each { |entry| yield entry }
  end
end

impl Report for Ledger
  def report : String
    lines = @entries.map { |entry| entry.label }
    lines << "held #{count(Kind::Held)}, sold #{count(Kind::Sold)}"
    lines.join("\\n")
  end
end
''',
        "app/words.iyi": '''module app/words

pub class Words(T)
  @held : Hash(T, Int32)
  @@made = 0

  def initialize
    @held = Hash(T, Int32).new
    @@made += 1
  end

  def put(key : T, value : Int32) : Nil
    @held[key] = value
    nil
  end

  def sum : Int64
    total = 0_i64
    @held.each_value { |value| total += value.to_i64 }
    total
  end

  def largest : Int32
    top = 0
    @held.each do |_key, value|
      top = value if value > top
    end
    top + @@made
  end
end
''',
    },
    "shapes": {
        "main.iyi": '''module app/main

import std/int
import app/shapes::{Shape, Round, Square, area_of}

abstract class Animal
  abstract def noise : String

  def twice : String
    noise + noise
  end
end

class Dog < Animal
  def noise : String
    "woof"
  end
end

class Cow < Animal
  property age : Int32 = 3

  def noise : String
    "moo#{age}"
  end
end

macro both(name, value)
  def {{name.id}}_one : Int32
    {{value}}
  end

  def {{name.id}}_two : Int32
    {{value}} * 2
  end
end

both(size, 21)

LIMIT = 40
TABLE = {"a" => 1, "b" => 2, "c" => 3}

def pick(n : Int32) : Int32 | String
  case n
  when 0 then 5
  when 1 then 7
  when 2 then 11
  when 3 then 13
  when 4 then 17
  when 5 then 19
  when 6 then "six"
  else
    n + LIMIT
  end
end

animals = [Dog.new, Cow.new] of Animal
animals.each { |animal| puts animal.twice }
puts size_one + size_two
9.times { |n| puts pick(n) }
shapes = [Round.new(2.0), Square.new(3.0)] of Shape
shapes.each { |shape| puts area_of(shape) }
puts TABLE.keys.join(" ")
group do |g|
  task = g.spawn { LIMIT * 3 }
  puts task.value
end
puts "%s" if LIMIT > 90
adder = ->(x : Int32) { x + LIMIT }
puts adder.call(4)
wide = 170141183460469231731687303715884105727_i128
puts wide % 1000003_i128
''',
        "app/shapes.iyi": '''module app/shapes

pub abstract class Shape
  abstract def area : Float64
end

pub class Round < Shape
  def initialize(@radius : Float64)
  end

  def area : Float64
    @radius * @radius * 3.14159
  end
end

pub class Square < Shape
  def initialize(@side : Float64)
  end

  def area : Float64
    @side * @side
  end
end

# The area, to the nearest whole.
pub def area_of(shape : Shape) : Int32
  shape.area.round.to_i
end
''',
    },
    "asked": {
        "main.iyi": '''module app/main

import app/words::{word, WORDS}

macro said(name)
  def {{name.id}} : String
    {{ env("SPARE_WORD") || "no word" }}
  end
end

said(first)

def counted(n : Int32) : Int32
  {% if env("SPARE_COUNT") == "2" %}
    n * 2 + 1
  {% else %}
    n + 40
  {% end %}
end

puts first
puts counted(3)
WORDS.each_with_index { |given, k| puts "#{k} #{given} #{word(k)}" }
{% if flag?(:spare) %}
  puts "spare " + first
{% end %}
''',
        "app/words.iyi": '''module app/words

pub WORDS = [{{ env("SPARE_WORD") || "one" }}, "two", "three"]

# The word at a place, as long as the environment says.
pub def word(at : Int32) : String
  WORDS[at % WORDS.size] * {{ (env("SPARE_COUNT") || "1").to_i }}
end
''',
    },
}
FLAGS = [[], [], [], [], ["--no-debug"], ["-Dspare"], ["--release"]]
# What a turn's builds have in their environment beside the work's own.
WORDS = [{}, {}, {"SPARE_WORD": ""}, {"SPARE_WORD": "a word"}, {"SPARE_WORD": "z" * 300}]
COUNTS = [{}, {}, {"SPARE_COUNT": "2"}, {"SPARE_COUNT": "3"}]
SWITCHES = [{}] * 15 + [{"IYI_NATIVE_REGALLOC": "pin"}]
LIBRARY = ["iyi/array.iyi", "iyi/string.iyi", "iyi/hash.iyi", "iyi/range.iyi", "iyi/atomic.iyi", "std/int.iyi", "std/base64.iyi", "std/random.iyi"]
IMPORTS = ["import std/base64::{Base64}", "import std/time::{Time}", "import std/random::{Random}", "import std/json::{Json}"]


def number(text, rng):
    places = [m for m in re.finditer(r"(?<![\w.#@$])\d+(?![\w.])", text)]
    if not places:
        return None
    m = rng.choice(places)
    return text[:m.start()] + str(rng.choice([0, 1, 2, 7, 63, 64, 255, 4096, 70000, int(m.group()) + 1])) + text[m.end():]


def string(text, rng):
    places = [m for m in re.finditer(r'"[a-z ]+"', text)]
    if not places:
        return None
    m = rng.choice(places)
    return text[:m.end() - 1] + rng.choice(["x", " more", "y" * 40]) + text[m.end() - 1:]


def at_line(text, rng, change):
    lines = text.split("\n")
    k = rng.randrange(1, len(lines))
    return "\n".join(change(lines, k))


def indent(line):
    return line[:len(line) - len(line.lstrip())]


def statement(text, rng):
    added = rng.choice(['puts "seen"', "spare = 3", "puts 12 * 4", 'puts [1, 2].map { |x| x + 1 }.join("-")', "nil", 'puts "a".size'])
    return at_line(text, rng, lambda lines, k: lines[:k] + [indent(lines[k]) + added] + lines[k:])


def comment(text, rng):
    if rng.random() < 0.5 and "# " in text:
        return text.replace("# ", "# " + rng.choice(["Now ", "Then "]), 1)
    return at_line(text, rng, lambda lines, k: lines[:k] + [indent(lines[k]) + "# %d" % rng.randrange(1000)] + lines[k:])


def blank(text, rng):
    return at_line(text, rng, lambda lines, k: lines[:k] + [""] * rng.randrange(1, 4) + lines[k:])


def gone(text, rng):
    return at_line(text, rng, lambda lines, k: lines[:k] + lines[k + 1:])


def twice(text, rng):
    return at_line(text, rng, lambda lines, k: lines[:k] + [lines[k]] + lines[k:])


def swapped(text, rng):
    return at_line(text, rng, lambda lines, k: lines[:k - 1] + [lines[k], lines[k - 1]] + lines[k + 1:])


def operator(text, rng):
    places = [m for m in re.finditer(r" (\+|-|\*|<|>|==) ", text)]
    if not places:
        return None
    m = rng.choice(places)
    return text[:m.start()] + " " + rng.choice({"<": ["<=", ">"], ">": [">=", "<"], "==": ["!="]}.get(m.group(1), ["+", "-", "*"])) + " " + text[m.end():]


def parameter(text, rng):
    places = [m for m in re.finditer(r"def (?!self)[a-z_]+\(([^()&]+)\)", text)]
    if not places:
        return None
    m = rng.choice(places)
    return text[:m.end(1)] + ", spare%d : Int32 = %d" % (rng.randrange(100), rng.randrange(9)) + text[m.end(1):]


def definition(text, rng):
    n = rng.randrange(1000)
    kind = rng.choice(["def", "class", "const"])
    if kind == "const":
        return text.rstrip("\n") + "\n\nSPARE%d = %d\nputs SPARE%d\n" % (n, n, n)
    if kind == "class":
        return text.rstrip("\n") + "\n\nclass Spare%d\n  getter n : Int32 = %d\nend\nputs Spare%d.new.n\n" % (n, n, n)
    return text.rstrip("\n") + "\n\ndef spare%d(x : Int32) : Int32\n  x * %d\nend\nputs spare%d(2)\n" % (n, n, n)


def field(text, rng):
    places = [m for m in re.finditer(r"\n(  )getter ", text)]
    if places and rng.random() < 0.7:
        m = rng.choice(places)
        return text[:m.start()] + "\n  getter spare%d : %s" % (rng.randrange(100), rng.choice(["Int32 = 1", "Int64 = 2_i64", "String = \"\"", "UInt8 = 3_u8", "Bool = true"])) + text[m.start():]
    return text.replace("Float64", rng.choice(["Float32", "Float64"]), 1) if "Float64" in text else None


def imported(text, rng):
    line = rng.choice(IMPORTS)
    if line in text:
        return text.replace(line + "\n", "", 1)
    head, _, rest = text.partition("\n")
    return head + "\n\n" + line + "\n" + rest


KINDS = [number, number, string, statement, statement, comment, comment, blank, gone, twice, swapped, operator, operator, parameter, definition, field, imported]


# A `fun` whose symbol is written: its own name is the one a backtrace tells, and nothing else of the code.
RECORD_PROGRAMS = {
    "named": {
        "main.iyi": '''@[Unsafe("a fun of a symbol that is written")]
import std/int

fun alpha = "shared_symbol"(x : Int32) : Int32
  x &+ 1
end

puts 41
''',
    },
}


def renamed(text, rng):
    for old, new in (("fun alpha =", "fun beta ="), ("fun beta =", "fun alpha =")):
        if old in text:
            return text.replace(old, new, 1)
    return None


# The edits of a library file: what is written there is in every program, and at its end stands no statement.
LIBRARY_KINDS = [number, number, comment, blank, operator, parameter]


# A constant nothing reads, after the code: the edit whose build may be the last one's.
def unused(text, rng):
    return text.rstrip("\n") + "\nUNUSED%d = %d\n" % (rng.randrange(1000000), rng.randrange(1000))


def written(directory):
    return {p.name: p.read_bytes() for p in sorted(directory.iterdir()) if p.is_file()}


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--iyi", required=True)
    parser.add_argument("--iyi-path", default=os.environ.get("IYI_PATH", ""))
    parser.add_argument("--edits", type=int, default=40)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--damage", type=int, default=9, metavar="P")
    parser.add_argument("--work", required=True)
    parser.add_argument("--library", action="store_true")
    parser.add_argument("--other")
    parser.add_argument("--other-path", default="")
    parser.add_argument("--cache")
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--record", action="store_true")
    parser.add_argument("programs", nargs="*", default=[])
    options = parser.parse_args()
    rng = random.Random(options.seed)
    work = pathlib.Path(options.work).resolve()
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    iyi = str(pathlib.Path(options.iyi).resolve())
    programs = {name: files for name, files in PROGRAMS.items() if not options.programs or name in options.programs}
    for name in options.programs:
        if name not in PROGRAMS:
            root = pathlib.Path(name)
            programs[root.name] = {str(p.relative_to(root)): p.read_text() for p in root.rglob("*.iyi")}
    out = work / "out"
    cache = pathlib.Path(options.cache).resolve() if options.cache else work / "cache"
    cache.mkdir(exist_ok=True)
    asked = {}
    library = {}
    if options.library:
        for part in ("iyi", "std"):
            shutil.copytree(pathlib.Path(options.iyi_path) / part, work / "library" / part)
        library = {path: (work / "library" / path).read_text() for path in LIBRARY if (work / "library" / path).exists()}
        pristine_library = dict(library)
        options.iyi_path = str(work / "library")
    compared = collections.Counter()
    refused = 0
    taken = [0, 0]
    flag_sets = [["--release"], ["--release"], ["--release", "-Dspare"], ["--release", "--no-debug"]] if options.record else FLAGS
    kinds = KINDS + [unused] * 8 + [renamed] * 6 if options.record else KINDS
    if options.record and not options.programs:
        programs.update(RECORD_PROGRAMS)

    def build(name, warm, flags, into=out, compiler=iyi, path=None):
        over = options.record and warm
        if over:
            into = work / ("record-" + name)
            # A --no-debug build writes no debug file, and an earlier turn's stays beside the program.
            if "--no-debug" in flags:
                for left in ("program.dwarf", "program.pdb"):
                    (into / left).unlink(missing_ok=True)
        else:
            shutil.rmtree(into, ignore_errors=True)
        into.mkdir(exist_ok=True)
        # Dot-less names: a Windows build names its .pdb after the program.
        command = [compiler, "build", "--stats", *([] if over else ["--force"]), *flags, "-o", str(into / "program"), "main.iyi"]
        # The record of an up-to-date check is no part of this, but with --record.
        env = dict(os.environ, IYI_CACHE_DIR=str(cache), **asked)
        if not over:
            env["IYI_DISABLE_BUILD_RECORD"] = "1"
        if path or options.iyi_path:
            env["IYI_PATH"] = path or options.iyi_path
        env.pop("IYI_DISABLE_CODE_CACHE", None)
        if not warm:
            env["IYI_DISABLE_CODE_CACHE"] = "1"
        return subprocess.Popen(command, cwd=work / name, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)

    def packs():
        return sorted(p for p in cache.iterdir() if p.name.startswith("code-") and not p.name.endswith(".tmp"))

    def spoil():
        found = packs()
        if not found:
            return "nothing"
        pack = rng.choice(found)
        data = bytearray(pack.read_bytes())
        if not data:
            return "nothing"
        how = rng.choice(["byte", "cut", "empty", "other", "gone", "zeroes"])
        if how == "byte":
            for _ in range(rng.choice([1, 1, 40])):
                data[rng.randrange(len(data))] ^= rng.randrange(1, 256)
        elif how == "cut":
            data = data[:rng.randrange(len(data))]
        elif how == "empty":
            data = b""
        elif how == "zeroes":
            at = rng.randrange(len(data))
            data[at:at + 4096] = bytes(len(data[at:at + 4096]))
        elif how == "other":
            data = rng.choice(found).read_bytes()
        if how == "gone":
            pack.unlink()
        else:
            pack.write_bytes(data)
        return how

    def spoil_record(name):
        memos = sorted(cache.glob("up-to-date-*.whole"))
        made = work / ("record-" + name) / "program"
        targets = memos + ([made] if made.exists() else [])
        if not targets:
            return "nothing"
        target = rng.choice(targets)
        data = bytearray(target.read_bytes())
        if not data:
            return "nothing"
        how = rng.choice(["byte", "cut", "empty"])
        if how == "byte":
            data[rng.randrange(len(data))] ^= rng.randrange(1, 256)
        elif how == "cut":
            data = data[:rng.randrange(len(data))]
        else:
            data = b""
        target.write_bytes(data)
        return "%s of the %s" % (how, "output" if target == made else "memo")

    filler = cache / "filler"

    # Leaves little of the cache's file system, or nothing: a pack is some hundred kilobytes.
    def fill():
        room = shutil.disk_usage(cache).free
        left = rng.choice([0, 0, 4096, 65536, 300000])
        with open(filler, "wb", buffering=0) as to:
            try:
                while room > left:
                    room -= to.write(bytes(min(65536, room - left)))
            except OSError:
                pass

    for name, files in programs.items():
        for path, text in files.items():
            target = work / name / path
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(text)
        (work / name / "iyi.mod").write_text("module app\n")
    state = {name: dict(files) for name, files in programs.items()}
    history = {name: [dict(files)] for name, files in programs.items()}
    names = list(programs)
    for name in names:
        started = build(name, True, [])
        told = started.communicate()[0]
        if started.returncode != 0:
            print("%s does not compile before any edit\n%s" % (name, told[-1500:]))
            return 1
    # A release build in between leaves the plain build's code where it is.
    for flags in (["--release"], []):
        told = build(names[0], True, flags).communicate()[0]
    kept = re.search(r" - (\d+)/(\d+) functions were reused", told)
    if kept is None or 2 * int(kept[1]) < int(kept[2]):
        print("a build after a --release one found %s of the functions the plain one left" % (kept[0] if kept else "none"))
        return 1
    done = 0
    turn = 0
    last = {}
    while done < options.edits:
        turn += 1
        name = rng.choice(names)
        in_library = bool(library) and rng.randrange(6) == 0
        path = rng.choice(sorted(library if in_library else state[name]))
        before = library[path] if in_library else state[name][path]
        if in_library:
            pristine = pristine_library[path]
            made = rng.choice(LIBRARY_KINDS)
            kind, after = ("library: undone", pristine) if before != pristine and rng.random() < 0.6 else ("library: " + made.__name__, made(before, rng))
        elif len(history[name]) > 3 and rng.random() < 0.08:
            kind, after = "undone", rng.choice(history[name][-12:])[path]
        elif rng.random() < 0.03:
            kind, after = "nothing", before
        else:
            made = rng.choice(kinds)
            kind, after = made.__name__, made(before, rng)
        if after is None:
            continue
        target = work / ("library" if in_library else name) / path
        target.write_text(after)
        asked = {**rng.choice(WORDS), **rng.choice(COUNTS), **rng.choice(SWITCHES)}
        flags = rng.choice(flag_sets)
        # Mostly with what the last turn's build was, or nothing could be written again.
        if options.record and (kind == "unused" or rng.random() < 0.75):
            flags, asked = last.get(name, (flags, asked))
        last[name] = (flags, asked)
        damaged = options.damage and rng.randrange(options.damage) == 0
        if damaged:
            compared["spoiled: " + (spoil_record(name) if options.record and rng.random() < 0.7 else spoil())] += 1
        # One record is one output's: two builds of it wait for each other.
        together = rng.randrange(25) == 0 and not options.record
        if options.other and rng.randrange(8) == 0:
            build(name, True, flags, work / "out3", str(pathlib.Path(options.other).resolve()), options.other_path or None).communicate()
            compared["after another compiler"] += 1
        full = options.full and rng.randrange(4) == 0
        if full:
            fill()
            compared["full"] += 1
        first = build(name, True, flags)
        second = build(name, True, flags, work / "out2") if together else None
        told = first.communicate()[0]
        reused = re.search(r" - (\d+)/(\d+) functions were reused", told)
        warm = written(work / ("record-" + name) if options.record else out)
        if options.record and "its executable is kept" in told:
            compared["written again"] += 1
        if second:
            second.communicate()
            compared["two at once"] += 1
            twin = written(work / "out2")
        if full:
            filler.unlink()
        cold_run = build(name, False, flags)
        cold_told = cold_run.communicate()[0]
        cold = written(out)
        if first.returncode != cold_run.returncode or (first.returncode not in (0, 1)):
            print("seed %d, turn %d, %s of %s/%s: warm exits %d, cold %d\n%s\n%s" % (options.seed, turn, kind, name, path, first.returncode, cold_run.returncode, told[-1500:], cold_told[-1500:]))
            return 1
        if "iyi: panic:" in told:
            print("seed %d, turn %d, %s of %s/%s: a thread stopped\n%s" % (options.seed, turn, kind, name, path, told[-1500:]))
            return 1
        if first.returncode != 0:
            refused += 1
            target.write_text(before)
            continue
        if warm != cold or (second and twin != cold):
            print("seed %d, turn %d, %s of %s/%s with %s: the build over the kept code is another one%s" % (options.seed, turn, kind, name, path, flags, " (spoiled before)" if damaged else ""))
            for file in sorted(set(warm) | set(cold)):
                a, b = warm.get(file, b""), cold.get(file, b"")
                if a != b:
                    print("  %s: %d and %d bytes, first apart at %s" % (file, len(a), len(b), next((i for i, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))))
            return 1
        if reused:
            taken[0] += int(reused[1])
            taken[1] += int(reused[2])
        if in_library:
            library[path] = after
        else:
            state[name][path] = after
            history[name].append(dict(state[name]))
        compared[kind] += 1
        done += 1
        # A program that has grown much is begun again.
        if sum(len(t) for t in state[name].values()) > 14000 or rng.random() < 0.01:
            state[name] = dict(programs[name])
            for file, text in state[name].items():
                (work / name / file).write_text(text)
    share = 100 * taken[0] // max(taken[1], 1)
    if options.record and not compared["written again"]:
        print("no build was written from the last one's")
        return 1
    if share < (50 if not options.full and not options.library else 20) and not options.record:
        print("only %d %% of the functions came from the kept code" % share)
        return 1
    left = [p.name for p in cache.iterdir() if p.name.endswith(".tmp")]
    if left:
        print("left in the cache: " + " ".join(left))
        return 1
    print("%d edits compared, %d did not compile, %d %% of the functions reused (seed %d): %s" % (done, refused, share, options.seed, ", ".join("%s %d" % item for item in sorted(compared.items()))))
    shutil.rmtree(work, ignore_errors=True)
    return 0


sys.exit(main())
