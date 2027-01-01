#!/usr/bin/env python3
"""`iyi build --debug` works, and the fields it describes are the fields
the object has.

iyi does not keep a class's type id in the object's struct: it lives in
the high half of the header word under the pointer (GC_DESIGN.md Stage
5), which is why a node of a binary tree is 16 bytes here and not 24.
Every place in codegen that indexes a field asks `iyi_object_layout?`
about that - except the one that wrote debug info, which kept Crystal's
rule that field zero is the type id and so asked for the field *after*
the last one for every class in the program.

What that cost, measured rather than reasoned about:

  * LLVM 21 and later, which is what a current distribution ships:
    `LLVMOffsetOfElement` past the last field calls
    `report_fatal_error`, so `iyi build --debug` aborted (SIGABRT) on
    every program it was given, `puts 1` included.
  * LLVM 20 and earlier: no abort, a garbage offset. The debug info
    said every field lived one field along, so a debugger showed the
    neighbour's bytes and the last field's were off the end.

So this gate holds four things: the build works, the offsets are the
ones iyi's layout requires, the debug information names the program's
variables and fields, and - where the machine has a debugger - the
debugger reads the values the program actually set.

The third is what a compiler that takes `--debug` and writes the lines
alone fails: its program runs, and a debugger has no variable to show.
`--one` leaves out the samples, which say nothing of who is asked.

The compiler written in iyi writes its own debug information, and tells
more: the block of a loop has names of its own, a union says which of
its members it holds, a virtual type and a String can be looked into.
`--port` asks for all of that, out of the program's own DWARF
(bench/lib/dwarf_info.py) or, on Windows, its program database (bench/lib/pdb_info.py),
and of the debuggers there are: gdb on Linux, lldb on macOS and Windows, and
Windows' own cdb. `--tool` says that the compiler is the native tool the back
end's gates build (src/compiler/tools/compile_native.iyi), which has a command
line of its own, and `--target TRIPLE` with it asks for a program of another
system, of which only what it says is read.

Teeth: against the commit before the fix, step 1 aborts here and step 3
reads 32/64/96 where it wants 0/32/64.

No external tool is needed. The offsets are read out of the LLVM IR the
compiler itself emits (`--emit llvm-ir`), because a gate that depends on
`llvm-dwarfdump` being in the image is a gate that quietly skips.
"""

import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

REPO = Path(__file__).resolve().parent.parent


def compiler(spec):
    """An absolute path to the compiler.

    One step below runs in the temporary directory so the `.ll` lands
    there, and `./bin/iyi` means nothing from inside it."""
    if os.path.isabs(spec):
        return spec
    local = REPO / spec
    if local.exists():
        return str(local.resolve())
    return shutil.which(spec) or spec


IYI = compiler(os.environ.get("IYI", "./bin/iyi"))
PORT = "--port" in sys.argv[1:]
TOOL = "--tool" in sys.argv[1:]
OTHER = sys.argv[sys.argv.index("--target") + 1] if "--target" in sys.argv[1:] else None
WINDOWS = "windows" in OTHER if OTHER else sys.platform == "win32"
EXE = ".exe" if WINDOWS else ""
# lldb's question for a class variable: the symbols answer it, not the expression parser, which lldb 27.3 has calling `Holder`
# ambiguous (the port writes a class's class variables in a namespace of its name, beside the struct). In a program database lldb
# looks for one by the last part of its name.
MADE = "target variable made" if WINDOWS else "target variable {}::made"
# The server lldb 23 runs a program by on Windows dies of an access violation at times, as it goes on by itself from a stop.
os.environ.setdefault("LLDB_USE_LLDB_SERVER", "0")
FEATURES = REPO / "bench/fixtures/debug_info/shapes.iyi"
OPTIMIZED = REPO / "bench/fixtures/debug_info/optimized.iyi"


def build(source, out, *flags, cwd=REPO):
    target = OTHER or {"linux": "x86_64-unknown-linux-gnu", "win32": "x86_64-pc-windows-msvc"}.get(sys.platform)
    target = ["--target", target] if target else []
    line = [IYI, str(source), "-o", str(out), "--prelude", *target, *flags] if TOOL else [IYI, "build", *flags, str(source), "-o", str(out)]
    return subprocess.run(line, capture_output=True, text=True, cwd=cwd)

# Three fields of known sizes, so the offsets are arithmetic and not a
# guess: two Int32s and a reference, which is 0, 4, 8 under iyi's layout
# and 4, 8, 16 under a layout with the type id in front.
FIXTURE = """class Shape
  getter width : Int32
  getter height : Int32
  getter name : String
  @plinth : Int32 = 7

  def initialize(@width : Int32, @height : Int32, @name : String)
  end

  def area : Int32
    gnomon = @width * @height
    gnomon
  end
end

shape = Shape.new(3, 4, "rect")
puts shape.area.inspect
"""

# name => offset in bits, as `!DIDerivedType` writes it (and omits at 0).
WANTED = {"width": 0, "height": 32, "name": 64}

# A local variable and a field without a getter: no symbol, line or text
# of the program has these names, so only what describes it to a debugger
# can.
NAMED = (b"gnomon\0", b"plinth\0")

MEMBER = re.compile(
    r'!DIDerivedType\(tag: DW_TAG_member, name: "(\w+)".*?'
    r'(?:offset: (\d+))?\)')

FAILURES = []


def step(name, ok, detail=""):
    print(f"debug info {'ok' if ok else 'FAIL'} {name}  {detail}")
    if not ok:
        FAILURES.append(name)


def described(work, binary):
    """The names of NAMED in *binary* or what the link wrote beside it:
    DWARF in the program on Linux and in a `.dwarf` on darwin, CodeView in
    a `.pdb` on Windows."""
    data = b"".join(path.read_bytes() for path in sorted(work.iterdir())
                    if path.is_file() and path.stem == binary and path.suffix not in (".iyi", ".ll"))
    return [name[:-1].decode() for name in NAMED if name in data]


# What --port asks of FEATURES.

def read(binary):
    """What a program tells a debugger: its DWARF, on darwin in what the link wrote beside it, and on Windows the program database."""
    from lib.dwarf_info import Dwarf
    from lib.pdb_info import CodeView
    if WINDOWS:
        return CodeView(binary.with_suffix(".pdb").read_bytes())
    beside = Path(f"{binary}.dwarf")
    return Dwarf((beside if beside.exists() else binary).read_bytes())


def port_steps(work, shape):
    if shape:
        fields = read(shape).units[0].named("struct", "Shape")
        found = {field.name: field.offset for field in fields.direct("member")} if fields else {}
        wanted = {name: bits // 8 for name, bits in WANTED.items()}
        step("the field offsets are iyi's, not Crystal's", {name: found.get(name) for name in wanted} == wanted, f"{found}")

    binary = work / ("features" + EXE)
    built = build(FEATURES, binary, "--debug")
    step("a program of every kind of type builds", built.returncode == 0, (built.stderr or built.stdout).strip()[:200])
    if built.returncode != 0:
        return
    if not OTHER:
        ran = subprocess.run([str(binary)], capture_output=True, text=True)
        step("and runs", ran.stdout.split() == ["161", "168", "42", "2"], ran.stdout.strip()[:90])
    dwarf = read(binary)
    unit = dwarf.units[0]
    described_steps(dwarf, unit)
    debugger = shutil.which("gdb")
    if OTHER:
        print("debug info ---- a program of another system, so what a debugger reads goes unchecked; the entries above are the claim")
    elif debugger and sys.platform == "linux":
        debugger_steps(debugger, binary, work)
    elif lldb := usable("lldb", r"C:\Program Files\LLVM\bin\lldb.exe"):
        lldb_steps(lldb, binary, work)
    else:
        print("debug info ---- no gdb or lldb here, so what a debugger reads goes unchecked; the entries above are the claim")
    if WINDOWS and not OTHER:
        cdb = usable("cdb", r"C:\Program Files (x86)\Windows Kits\10\Debuggers\x64\cdb.exe") or usable("cdbX64")
        if cdb:
            cdb_steps(cdb, binary, work, dwarf)
        else:
            print("debug info ---- no cdb here, so what Microsoft's debugger reads goes unchecked")
    release_steps(work)
    if not TOOL:
        # An object for another linker: one without a word for a debugger, and none of it said, would look like any other.
        made = subprocess.run([IYI, "build", "--debug", "--cross-compile", "--target", "aarch64-apple-darwin", str(FEATURES), "-o", str(work / "object")], capture_output=True, text=True)
        told = b"__debug_info" in (work / "object.o").read_bytes() if made.returncode == 0 else False
        step("an object for macOS tells a debugger of the program, or the build says that it does not", made.returncode == 0 and (told or "nothing for a debugger (--debug)" in made.stderr), made.stderr.strip()[:200])
    if "--one" not in sys.argv[1:]:
        samples_step(work)


def code_of(path):
    """The code and data a program is loaded with: the rest of the file is a debugger's."""
    data = path.read_bytes()
    if data[:4] == b"\x7fELF":
        starts = [struct.unpack_from("<IIQQQQ", data, 64 + 56 * k) for k in range(struct.unpack_from("<H", data, 56)[0])]
        # The first segment begins with the file's own header, which says where the sections are.
        return [(head[3], data[max(head[2], 64):head[2] + head[5]]) for head in starts if head[0] == 1]
    if data[:2] == b"MZ":
        return data
    found, at = [], 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, size = struct.unpack_from("<II", data, at)
        if command == 0x19 and data[at + 8:at + 24].rstrip(b"\0") != b"__LINKEDIT":
            address, _, start, length = struct.unpack_from("<QQQQ", data, at + 24)
            found.append((address, data[start:start + length]))
        at += size
    return found


def return_steps(work, gdb, lldb, *flags):
    """Instruction by instruction from a function's first to its return: ahead of its first statement the arguments are not where
    they will be, and behind the instruction that gives the frame back its base is the caller's."""
    kind = " ".join(flags)
    binary = work / f"returns{len(flags)}" / ("optimized" + EXE)
    binary.parent.mkdir()
    built = build(OPTIMIZED, binary, *flags)
    step(f"{kind}: a program with an argument on the stack builds", built.returncode == 0, (built.stderr or built.stdout).strip()[:200])
    if built.returncode != 0:
        return
    info = read(binary)
    many = info.units[0].named("function", "many")
    nine = next(entry for entry in many.direct("argument") if entry.name == "nine")
    end = info.last_place(many, nine)
    based = WINDOWS or (OTHER or sys.platform).endswith("darwin")
    step(f"{kind}: a frame's base is no place at the return", end < many.low + many.high if based else end <= many.low + many.high, f"{end:#x} of {many.low + many.high:#x}")
    if not gdb and not lldb:
        return
    if not gdb and not WINDOWS:
        may_be_started(binary)
    names, turns = [*"abcdefgh", "nine", "both"], 70
    right = {name: {str(k + 1)} for k, name in enumerate(names)} | {"both": {"10", "0"}}
    words = ["info args", "info locals", "nexti"] if gdb else ["frame variable", "thread step-inst-over"]
    answers = (gdb_says if gdb else lldb_says)(gdb or lldb, binary, "*many", *words * turns)
    seen, stops, left = [], 0, False
    for k in range(turns):
        here = values_said("\n".join(answers[k * len(words):(k + 1) * len(words) - 1]))
        # The way back is in the main code, where neither is known.
        if "nine" not in dict(here):
            left = True
            break
        stops += 1
        seen += here
    told = [name for name, value in seen if name == "nine" and not gone(value)]
    step(f"{kind}: no step through a function reads what it is not", left and stops > 5 and len(told) > 5 and not misread(seen, right),
         f"{stops} stops, {len(told)} with the argument; {misread(seen, right)[:3]}")


def widened_steps(work, gdb, lldb):
    """Instruction by instruction through a function that makes its result where an argument stands."""
    binary = work / "returns2" / ("optimized" + EXE)
    words, turns = ["info args", "stepi"] if gdb else ["frame variable", "thread step-inst"], 8
    answers = (gdb_says if gdb else lldb_says)(gdb or lldb, binary, "*widened", *words * turns)
    seen = []
    for k in range(turns):
        here = values_said(answers[2 * k])
        if "whole" not in dict(here):  # it has returned
            break
        seen += here
    told = [value for name, value in seen if name == "whole" and not gone(value)]
    step("an argument is not read where a result is half made", bool(told) and not misread(seen, {"whole": {"5"}, "part": {"4"}}), f"{seen}")


# A Win64 function with no frame record tells of its places from rsp. Its fifth argument, which nothing reads, is left
# on the stack: above the frame, the pushes, the return address and the 32 bytes of shadow space. `held` pushes and
# allocates; `popped` only pushes, so its epilogue moves rsp by its pops alone.
UNREAD = """@[NoInline]
def held(a : Int64, b : Int64, c : Int64, d : Int64, e : Int64) : Int64
  x = popped(a, b, c, d, 1_i64)
  y = popped(x, a, b, c, 2_i64)
  x &+ y &+ a &+ b &+ c &+ d
end

@[NoInline]
def popped(a : Int64, b : Int64, c : Int64, d : Int64, e : Int64) : Int64
  p = a &* b
  q = b &* c
  r = c &* d
  s = d &* a
  t = a &+ c
  u = b &+ d
  v = a ^ d
  w = b ^ c
  (p &+ q &* r) ^ (s &+ t &* u) ^ (v &+ w &* p) ^ (q &+ s &* v) ^ (r &+ t &* w) ^ (u &+ a &* b &* c &* d)
end

puts held(1_i64, 2_i64, 3_i64, 4_i64, 5_i64)
"""


def frame_of(image, section, offset):
    """Of the function at *offset* of *section* of the PE *image*: what its unwind codes allocate and push, how many
    registers they push, and the offset in it of its first `pop`."""
    u16 = lambda at: struct.unpack_from("<H", image, at)[0]
    u32 = lambda at: struct.unpack_from("<I", image, at)[0]
    coff = u32(0x3C) + 4
    optional = coff + 20
    headers = [optional + u16(coff + 16) + 40 * k for k in range(u16(coff + 2))]
    at = lambda rva: next(u32(h + 20) + rva - u32(h + 12) for h in headers if u32(h + 12) <= rva < u32(h + 12) + u32(h + 16))
    rva = u32(headers[section - 1] + 12) + offset
    table, size = u32(optional + 136), u32(optional + 140)
    row = next(r for r in range(at(table), at(table) + size, 12) if u32(r) == rva)
    info = at(u32(row + 8))
    allocated = pushes = k = 0
    while k < image[info + 2]:
        op, operand = image[info + 5 + 2 * k] & 15, image[info + 5 + 2 * k] >> 4
        slots = 1
        if op == 0:
            pushes += 1
        elif op == 2:
            allocated += 8 * operand + 8
        elif op == 1:
            slots = 2 if operand == 0 else 3
            allocated += 8 * u16(info + 6 + 2 * k) if operand == 0 else u32(info + 6 + 2 * k)
        elif op in (8, 9):
            slots = 2 if op == 8 else 3
        k += slots
    # Back over the `ret` and the pops in front of it.
    first = at(u32(row + 4)) - 1
    code = at(rva)
    if image[first] != 0xC3:
        return allocated + 8 * pushes, pushes, None
    for _ in range(pushes):
        first -= 2 if image[first - 2] == 0x41 else 1
    return allocated + 8 * pushes, pushes, first - code


def unread_argument_steps(work):
    source, binary = work / "unread.iyi", work / ("unread" + EXE)
    source.write_text(UNREAD)
    built = build(source, binary, "--debug", "--release")
    if built.returncode != 0:
        step("a program that leaves an argument unread builds", False, (built.stderr or built.stdout).strip()[:200])
        return
    unit = read(binary).units[0]
    for name in ("held", "popped"):
        function = next(entry for entry in unit.direct("function") if entry.name == name)
        fifth = next(entry for entry in function.children if entry.name == "e")
        frame, pushes, popping = frame_of(binary.read_bytes(), function.section, function.low)
        places = [(register, offset) for register, offset, _, _ in fifth.places]
        # 335 is CodeView's rsp.
        step(f"an argument {name} never reads is told of where the caller left it", places != [] and set(places) == {(335, frame + 40)},
             f"{places}, and rsp + {frame + 40} holds it")
        if name == "popped":
            ends = max((end - function.low for _, _, _, end in fifth.places), default=0)
            step("and not behind a pop that has moved rsp", pushes > 0 and popping is not None and ends <= popping + 2,
                 f"told of up to {ends}, the first of {pushes} pops is at {popping}")


def release_steps(work):
    """An optimized program's code is what it is without --debug, and what is told of it is right or is said to be gone."""
    told, plain = work / "told" / ("fast" + EXE), work / "plain" / ("fast" + EXE)
    for binary, flags in ((told, ["--debug", "--release"]), (plain, ["--release"])):
        binary.parent.mkdir()
        built = build(FEATURES, binary, *flags)
        if built.returncode != 0:
            step("an optimized program builds with --debug", False, (built.stderr or built.stdout).strip()[:200])
            return
    step("--debug changes no code of an optimized program", code_of(told) == code_of(plain))
    info = read(told)
    unit = info.units[0]
    inside = [entry.name for entry in unit.named("function", "tour").each("inlined")]
    step("an optimized function tells what was called in it", {"look", "animal"} <= set(inside), f"{inside}")
    if WINDOWS:
        look = next(entry for entry in unit.named("function", "tour").each("inlined") if entry.name == "look")
        step("in the lines of its own file", Path(look.file).name == FEATURES.name and {marked_lines(FEATURES)[mark] for mark in ("in-inner", "in-look")} <= look.lines, f"{look.file} {sorted(look.lines)}")
        takes = [info.spelled(info.entries.get(kind)) for kind in info.entries[unit.named("function", "tour").type].takes]
        step("and takes what it did", len(takes) == 3, f"{takes}")
        unread_argument_steps(work)
    astray = []

    def within(entry, runs):
        taken = []
        for scope in entry.children:
            if scope.tag in ("argument", "variable"):
                info.spelled(info.type_of(scope))
                places = info.places(scope)
                if places == "always" or not all(start < end for start, end in places):
                    astray.append(f"{scope.name} of {entry.name} is {places}")
            if scope.tag not in ("inlined", "scope"):
                continue
            own = info.runs(scope, unit)
            if any(start >= end for start, end in own) or not all(any(a <= start and end <= b for a, b in runs) for start, end in own):
                astray.append(f"{scope.name or 'a scope'} {own} outside {runs}")
            if scope.tag == "inlined" and 0 in (getattr(scope, "call_file", 1), getattr(scope, "call_line", 1)):
                astray.append(f"{scope.name} is called in no place")
            taken += own
            within(scope, own)
        taken.sort()
        if any(end > start for (_, end), (start, _) in zip(taken, taken[1:])):
            astray.append(f"code of {entry.name or 'a scope'} is in two of its scopes")

    for function in unit.direct("function"):
        within(function, [(function.low, function.low + function.high)])
    step("no variable of an optimized program has one place for all of its code", not astray, f"{astray[:2]}")
    if OTHER:
        return_steps(work, None, None, "--debug")
        return_steps(work, None, None, "--debug", "--release")
        return
    gdb = shutil.which("gdb") if sys.platform == "linux" else None
    lldb = None if gdb else usable("lldb", r"C:\Program Files\LLVM\bin\lldb.exe")
    return_steps(work, gdb, lldb, "--debug")
    return_steps(work, gdb, lldb, "--debug", "--release")
    if gdb or lldb:
        widened_steps(work, gdb, lldb)
    if not gdb and not lldb:
        return
    if not gdb and not WINDOWS:
        may_be_started(told)
    inlined_steps(gdb, lldb, told, FEATURES)
    argument_steps(work, gdb, lldb)
    if WINDOWS:
        linker_steps(work, lldb)


def inlined_steps(gdb, lldb, binary, source):
    """What a debugger reads in an optimized program, stopped in a function that was inlined."""
    asked = ["backtrace", "info args", "info locals", "print Holder::made"] if gdb else ["bt", "frame variable", MADE.format("Holder")]
    frames, *variables, made = (gdb_says if gdb else lldb_says)(gdb or lldb, binary, f"{source.name}:{marked_lines(source)['in-inner']}", *asked)
    step("a stop in an inlined function has the frames of the program",
         bool(re.search(r"#0:? .*look ?\(.*#1:? .*tour ?\(.*#2:? .*__iyi_main", frames, re.S)), frames[:600])
    # The first time there; what a debugger does not say is gone, it says wrong.
    right = {"times": {"2"}, "i": {"100", "0", "7"}, "seen": {"0"}, "j": {"0"}}
    seen = values_said("\n".join(variables))
    # Apple's lldb leaves out a local that is nowhere.
    named = {"times"} if sys.platform == "darwin" else set(right)
    step("and no variable of it reads as what it is not", {name for name, _ in seen} >= named and not misread(seen, right), f"{misread(seen, right) or seen}")
    step("a class variable of an optimized program is read", bool(re.search(r"(?:= |\) )41$", made)), made)


def linker_steps(work, lldb):
    """The same of a program Microsoft's linker links, which writes the database from what the object tells."""
    source = work / "linked.iyi"
    source.write_text('@[Unsafe("asks Windows for a word")]\n' + FEATURES.read_text(encoding="utf-8")
                      + '\n@[Link("shell32")]\nlib LibShell\n  fun admin = IsUserAnAdmin : Int32\nend\n\nputs LibShell.admin >= 0\n', encoding="utf-8")
    lines = marked_lines(source)
    for folder, flags in (("linked", ["--debug"]), ("fast-linked", ["--debug", "--release"])):
        binary = work / folder / ("linked" + EXE)
        binary.parent.mkdir()
        built = build(source, binary, *flags)
        step(f"a program for Microsoft's linker builds with {' '.join(flags)}", built.returncode == 0, (built.stderr or built.stdout).strip()[:300])
        if built.returncode != 0:
            continue
        if "--release" in flags:
            inlined_steps(None, lldb, binary, source)
            continue
        says("lldb: its variables", lldb_says(lldb, binary, f"{source.name}:{lines['in-tour']}", "frame variable", "p *(Dog *) beast", MADE.format("Holder")),
             r"text = 0x\w+\n.*color = Green\n.*point = \{\s*x = 6\s*y = 4\.5\s*\}.*count = \{\s*type_id = Int32\s*union = \{\s*Int32 = 2.*total = 161", "legs = 4.*name = 0x", r"\b41\b")
        says("lldb: its blocks", lldb_says(lldb, binary, f"{source.name}:{lines['in-inner']}", "frame variable", "bt", passes=3),
             r"times = 2\n.* i = 100\n.* seen = 25\n.* i = 1\n.* j = 2\n.* i = 9$", r"frame #0: .*look\(self=0x\w+, times=2\) at .*frame #1: .*tour\(.*frame #2: .*__iyi_main")


def values_said(text):
    """The variables and their values in what a debugger says of them, a line each."""
    return [(name, value) for name, value in re.findall(r"(?m)^(?:\(\w[^=]*\) )?(\w+) = (.*)$", text)]


def gone(value):
    """Whether a debugger says that it has no value. Where a function on arm64 has no frame, gdb names the frame's base."""
    return bool(re.search("optimized out|not available|unavailable|Could not find the frame base", value))


def misread(seen, right):
    """The values that are none of *right*'s. What a debugger adds behind a character's number is not asked."""
    return [(name, value) for name, value in seen if name in right and not {value, value.split(" ")[0]} & right[name] and not gone(value)]


def argument_steps(work, gdb, lldb):
    """The arguments of functions that stay functions: read while they are anywhere, and gone from then on."""
    binary = work / "told" / ("optimized" + EXE)
    built = build(OPTIMIZED, binary, "--debug", "--release")
    step("a program with arguments in registers builds", built.returncode == 0, (built.stderr or built.stdout).strip()[:200])
    if built.returncode != 0:
        return
    if not gdb and not WINDOWS:
        may_be_started(binary)
    lines = marked_lines(OPTIMIZED)
    asked = ["info args", "print self->width"] if gdb else ["frame variable", "p self->width"]

    def ask(where, *questions, passes=0):
        return (gdb_says if gdb else lldb_says)(gdb or lldb, binary, f"{OPTIMIZED.name}:{lines[where]}", *questions, passes=passes)

    turns = [{"depth": {"6"}, "ratio": {"2.5"}, "firm": {"true"}, "mark": {"75", "U+004B", "U+0x0000004b"}, "self": None},
             {"depth": {"1"}, "ratio": {"1"}, "firm": {"false"}, "mark": {"65", "U+0041", "U+0x00000041"}, "self": None}]
    for turn, right in enumerate(turns):
        there = {name: values for name, values in right.items() if values}
        values, width = ask("at-entry", *asked, passes=turn)
        seen = values_said(values)
        step(f"call {turn + 1}: the arguments are read where they arrived", not misread(seen, there) and {name for name, value in seen if not gone(value)} >= set(right)
             and bool(re.search(r"(?:= |\) )7$", width)), f"{seen} {width}")
        values, width = ask("at-end", *asked, passes=turn)
        seen = values_said(values)
        step(f"call {turn + 1}: at the end of the function none reads as what it is not", {name for name, _ in seen} >= set(right) and not misread(seen, there)
             and (gone(dict(seen).get("self", "")) or bool(re.search(r"(?:= |\) )7$", width))), f"{seen} {width}")
        _, values, width = ask("in-told", "up", *asked, passes=2 + 3 * turn)
        seen = values_said(values)
        step(f"call {turn + 1}: nor under another frame", {name for name, _ in seen} >= set(right) and not misread(seen, there)
             and (gone(dict(seen).get("self", "")) or bool(re.search(r"(?:= |\) )7$", width))), f"{seen} {width}")
    made, = ask("at-hoisted", "print Tally::made" if gdb else MADE.format("Tally"))
    step("a line whose work is done ahead of the loop is stopped at in the loop", bool(re.search(r"(?:= |\) )1$", made)), made)
    frames, = ask("at-written-out", "backtrace" if gdb else "bt")
    step("a stop in a loop written out has the frames of the program", bool(re.search(r"#0:? .*shares ?\(.*#1:? .*shared ?\(", frames, re.S)), frames[:600])
    seen = values_said(ask("at-summed", *asked[:1])[0])
    step("an argument is still told of behind the first instruction that reads it", ("whole", "5") in seen, f"{seen}")
    if gdb:
        # Where the array's elements have been copied: in the way the loop seldom takes, the copying of `<<` in it.
        grown = next(k for k, line in enumerate((REPO / "src/iyi/array.iyi").read_text(encoding="utf-8").split("\n"), 1) if line.strip() == "buffer.copy_from(@buffer, @size)")
        frames, = gdb_says(gdb, binary, f"array.iyi:{grown}", "backtrace")
        step("an argument set aside on a way seldom taken is read there", bool(re.search(r"gathered ?\(.*a=1, b=2, c=3, d=4\)", frames)), frames[:600])


def may_be_started(binary):
    """Without this right only a person at the machine may let lldb start the program."""
    right = binary.parent / "right.plist"
    right.write_text('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>')
    subprocess.run(["codesign", "-s", "-", "-f", "--entitlements", str(right), str(binary)], check=True, capture_output=True)


def described_steps(dwarf, unit):
    """What the entries say, read without a debugger."""
    def typed(entry):
        return {child.name: dwarf.spelled(dwarf.type_of(child)) for child in entry.children if child.tag in ("argument", "variable")}

    step("the unit is named by the program's own file", unit.name == str(FEATURES), unit.name)
    kinds = {entry.name: dwarf.fields(entry) for entry in unit.named("function", "tour").direct("variable")}
    said = typed(unit.named("function", "tour"))
    wanted = {"text": "String*", "color": "Color", "point": "Point", "none": "(Int32 | String | Nil)", "beast": "Animal*",
              "pair": "Tuple(Int32, String)", "list": "Array(Int32)*", "letter": "Char", "base": "Int32", "holder": "Holder*", "total": "Int32"}
    step("a function's arguments and locals have their types", {name: said.get(name) for name in wanted} == wanted, f"{said}")

    held = kinds["count"]
    kind, value = held.direct("member")
    names = {member.name for member in dwarf.type_of(kind).direct("enumerator")}
    parts = {member.name: dwarf.spelled(dwarf.type_of(member)) for member in dwarf.type_of(value).direct("member")}
    step("a union tells what it may hold", names == {"Int32", "String", "Nil"} and parts == {"Int32": "Int32", "String": "String*"}
         and (kind.offset, value.offset) == (0, 8), f"{names} {parts}")

    text = {member.name: dwarf.type_of(member) for member in unit.named("struct", "String").direct("member")}
    step("a String's text is an array with no end", dwarf.spelled(text["c"]) == "char[]", dwarf.spelled(text["c"]))
    colors = {member.name: member.value for member in unit.named("enum", "Color").direct("enumerator")}
    step("an enum has its names and values", colors == {"Red": 0, "Green": 5}, f"{colors}")

    look = unit.named("function", "look")
    scopes = [sorted(typed(scope)) for scope in look.each("scope")]
    step("each block and each inlined def is a scope of its own", typed(look).keys() >= {"self", "times", "i", "seen"} and "j" not in typed(look)
         and ["i"] in scopes and ["i", "j"] in scopes and ["j", "n", "self"] in scopes, f"{sorted(typed(look))} {scopes}")

    astray = []

    def within(entry, runs):
        for scope in entry.direct("scope"):
            own = dwarf.runs(scope, unit)
            if any(start >= end for start, end in own) or not all(any(a <= start and end <= b for a, b in runs) for start, end in own):
                astray.append(f"{entry.name or 'a scope'} {own} outside {runs}")
            within(scope, own)

    functions = unit.direct("function")
    for function in functions:
        within(function, [(function.low, function.low + function.high)])
        for entry in list(function.each("variable")) + list(function.each("argument")):
            dwarf.spelled(dwarf.type_of(entry))
    step("every scope's code lies in the scope around it", not astray and len(functions) > 100, f"{len(functions)} functions {astray[:2]}")


def marked_lines(source):
    return {line.rsplit("# ", 1)[1]: k + 1 for k, line in enumerate(source.read_text().split("\n")) if "# in-" in line or "# at-" in line}


def says(name, answers, *wanted):
    missing = [want for answer, want in zip(answers, wanted) if not re.search(want, answer, re.S)]
    step(name, not missing, f"wanted {missing[0]!r} in {answers}"[:700] if missing else "")


def usable(*names):
    """The first of these programs that starts here: one that lies on the disk may lack a library of its own."""
    for name in names:
        found = shutil.which(name)
        try:
            if found and subprocess.run([found, "--version" if "lldb" in name else "-version"], capture_output=True, stdin=subprocess.DEVNULL, timeout=60).returncode == 0:
                return found
        except (OSError, subprocess.TimeoutExpired):
            pass
    return None


def lldb_says(lldb, binary, place, *questions, passes=0):
    """lldb's answers at the *passes*-th arrival at a place: `file:line`, a function by its first statement, or behind a `*` by its
    first byte. On macOS by the `.dwarf` beside the program."""
    file, _, line = place.partition(":")
    words = [] if WINDOWS else ["target symbols add " + str(binary) + ".dwarf"]
    words += [f"breakpoint set -f {file} -l {line}" if line else f"breakpoint set -K false -n {place[1:]}" if place[0] == "*" else f"breakpoint set -n {place}", "run", *["continue"] * passes, *questions, "quit"]
    script = binary.parent / "asked"
    script.write_text("\n".join(words) + "\n")
    session = subprocess.run([lldb, "-b", "-s", str(script), str(binary)], capture_output=True, text=True, encoding="utf-8", errors="replace", cwd=binary.parent, timeout=300)
    # It says each line it takes before the answer.
    said = [part.partition("\n") for part in re.split(r"(?m)^\(lldb\) ", session.stdout)]
    answers = []
    for question in questions:
        at = next((k for k, part in enumerate(said) if part[0].strip() == question), None)
        answers.append(said[at][2].strip() if at is not None else (session.stdout + session.stderr).strip()[-500:])
        said = said[at + 1:] if at is not None else said
    return answers


def gdb_says(debugger, binary, place, *questions, passes=0):
    """gdb's answers at the *passes*-th arrival at a line, or at a function's first statement."""
    words = [debugger, "-q", "-batch", "-ex", "set debuginfod enabled off", "-ex", "break " + place, "-ex", "run"]
    words += [word for _ in range(passes) for word in ("-ex", "continue")]
    for question in questions:
        words += ["-ex", "echo \\n<<<\\n", "-ex", question]
    session = subprocess.run([*words, str(binary)], capture_output=True, text=True, cwd=binary.parent, timeout=120, env=dict(os.environ, LC_ALL="C"))
    parts = [part.strip() for part in session.stdout.split("<<<")[1:]]
    return parts + [""] * (len(questions) - len(parts))


def lldb_steps(lldb, binary, work):
    """What lldb reads."""
    if not WINDOWS:
        may_be_started(binary)
    lines = marked_lines(FEATURES)

    def ask(where, *questions, passes=0):
        return lldb_says(lldb, binary, f"{FEATURES.name}:{lines[where]}" if where in lines else where, *questions, passes=passes)

    # A program database has no array without an end: the text is told of by its first byte.
    says("lldb: a stop at a function has its arguments", ask("tour", "frame variable", "p *text", "p (char *)text->c"),
         r"text = 0x\w+\n.*color = Green\n.*point = \{\s*x = 6\s*y = 4\.5\s*\}.*none = \{\s*type_id = Nil", 'length = 4, c = "r"' if WINDOWS else 'length = 4, c = "rect"', '"rect"$')
    says("lldb: locals of every kind", ask("in-tour", "frame variable", "p *(Dog *) beast", "p list->buffer[1]", MADE.format("Holder")),
         r"word = \{\s*type_id = String.*count = \{\s*type_id = Int32\s*union = \{\s*Int32 = 2.*pair = \{\s*\[0\] = 7.*named = \(left = 1\.5, right = true\).*total = 161", "legs = 4.*name = 0x", r"\b20\b", r"\b41\b")
    says("lldb: a block's names are its own", ask("in-inner", "frame variable", passes=3), r"times = 2\n.* i = 100\n.* seen = 25\n.* i = 1\n.* j = 2\n.* i = 9$")
    says("lldb: a closure reads what it captured", ask("in-closure", "frame variable"), r"k = 4\n.*base = 3")
    says("lldb: a struct's self is the struct", ask("in-scaled", "frame variable", "p self.y"), r"self = \{\s*x = 6\s*y = 4\.5\s*\}\n.*by = 3\n.*grown = 18", r"\b4\.5$")
    says("lldb: the frames of a stop", ask("in-inner", "bt"), r"frame #0: .*look\(self=0x\w+, times=2\) at .*frame #1: .*tour\(.*color=Green.*frame #2: .*__iyi_main")


def cdb_steps(cdb, binary, work, told):
    """What Microsoft's debugger reads, stopped at places in the code: it looks for a line by a name the program's own system wrote."""
    lines = marked_lines(FEATURES)
    name = binary.stem
    image = binary.read_bytes()
    header = struct.unpack_from("<I", image, 60)[0]
    code, = struct.unpack_from("<I", image, header + 24 + struct.unpack_from("<H", image, header + 20)[0] + 12)

    def ask(where, *questions):
        script = [f"bu {name}+{code + told.address(FEATURES.name, lines[where]):#x}", "g"] + [word for question in questions for word in (".echo <<<", question)] + [".echo <<<", "q"]
        session = subprocess.run([cdb, "-y", str(work), str(binary)], input="\n".join(script) + "\n", capture_output=True, text=True, encoding="utf-8", errors="replace", cwd=work, timeout=300)
        parts = [re.sub(r"(?m)^\d+:\d+> ", "", part).strip() for part in session.stdout.split("<<<\n")[1:]]
        return parts[:len(questions)] + [session.stdout.strip()[-500:]] * (len(questions) - len(parts))

    says("cdb: arguments and locals of every kind", ask("in-tour", "dv /t", "?? *(Dog*)beast", "?? list->buffer[1]", "?? count", "?? pair", "da @@(&text->c)", f"x {name}!Holder::made"),
         r"text = 0x.*Color color = Green \(0n5\).*letter = 0x51 'Q'.*int total = 0n161", r"legs\s+: 0n4\s.*name\s+: 0x", r"^int 0n20$", r"type_id\s+: \w+ \( Int32 \)", r"\[0\]\s+: 0n7", '"rect"', r"Holder::made = 0n41")
    says("cdb: a block's names and what a closure captured", ask("in-inner", "dv") + ask("in-closure", "dv", "?? base"), r"^i = 0n7\s+i = 0n0\s+j = 0n0\s+self = 0x.*times = 0n2\s+i = 0n100\s+seen = 0n0$", r"k = 0n4\s+base = 0n3", r"int 0n3$")
    says("cdb: a struct's self is the struct", ask("in-scaled", "?? self", "?? grown"), r"x\s+: 0n6\s.*y\s+: 4\.5", r"int 0n18$")


def debugger_steps(debugger, binary, work):
    """What gdb reads at the lines FEATURES marks."""
    lines = marked_lines(FEATURES)

    def ask(where, *questions, passes=0):
        return gdb_says(debugger, binary, f"{FEATURES.name}:{lines[where]}" if where in lines else where, *questions, passes=passes)

    says("gdb: a stop at a function has its arguments", ask("tour", "info args", "print *text", "print point.y"),
         r"^text = 0x\w+.*\ncolor = Color::Green\npoint = \{x = 6, y = 4\.5\}$", r'length = 4, c = 0x\w+.* "rect"\}$', r"= 4\.5$")
    says("gdb: locals of every kind", ask("in-tour", "info locals", "print *(Dog *) beast", "print *list.buffer@list.size", "print *holder"),
         r"none = \{type_id = type_id::Nil,.*word = \{type_id = type_id::String, union = \{Int32 = [-\d]+, String = 0x.*"
         r"count = \{type_id = type_id::Int32, union = \{Int32 = 2,.*pair = \{\[0\] = 7, \[1\] = 0x.*named = \{left = 1\.5, right = true\}.*letter = 81.*total = 161",
         r"= \{legs = 4, name = 0x", r"= \{10, 20, 30\}$", r"value = \{type_id = type_id::Int32, union = \{Int32 = 2,")
    says("gdb: a block's names are its own", ask("in-inner", "info locals", "print i", "info args", passes=3),
         r"^i = 9\ni = 1\nj = 2\ni = 100\nseen = 25$", r"= 9$", r"self = 0x\w+\ntimes = 2$")
    says("gdb: and the yielding def's are not the block's", ask("in-twice", "info locals", passes=1), r"^self = 0x\w+\nn = 1\nj = 1000\n")
    says("gdb: a closure reads what it captured", ask("in-closure", "print base", "print k"), "= 3$", "= 4$")
    says("gdb: a struct's self is the struct", ask("in-scaled", "print self", "info locals", "print by"), r"= \{x = 6, y = 4\.5\}$", "grown = 18", "= 3$")
    says("gdb: constants and class variables", ask("at-top", "print Holder::LIMITS->size", "print Holder::made", "print top"), "= 2$", "= 41$", "= 168$")
    says("gdb: before an assignment a variable is nil", ask("tour", "print word", "print list", "print total"),
         r"= \{type_id = type_id::Nil, union = \{Int32 = 0, String = 0x0\}\}$", r"= \(Array\(Int32\) \*\) 0x0$", "= 0$")
    says("gdb: a stop at a function is at its first statement", ask("still", "info locals", "next", "print first"),
         r"^first = 0\nsecond = 0$", r"second = first \+ 2", "= 20$")
    says("gdb: also where a macro wrote all of it in one place", ask("sum_doubled", "info args"), r"^n = 10$")
    says("gdb: a stop at a constructor is not at another class's field", ask("in-named", "frame", passes=0) + ask("in-named", "frame", passes=1),
         rf"^#0  initialize \(self=0x\w+, name=[^\n]*:{lines['in-named'] + 1}\n", rf"^#0  new[^\n]*:{lines['in-named'] + 1}\n")
    says("gdb: ptype", ask("in-tour", "ptype beast", "ptype color"), r"struct Animal \{\s*Int32 legs;\s*\} \*", r"enum class Color : Int32 \{Color::Red, Color::Green = 5\}")
    says("gdb: a step goes from line to line", ask("scaled", "next", "print grown", "finish"), r"in-scaled", "= 18$", r"Value returned is \$\d+ = 18")
    says("gdb: the frames of a stop", ask("in-inner", "backtrace"), r"^#0  look \(self=0x\w+, times=2\) at .*\n#1  .*tour \(.*color=Color::Green, .*\n#2  .*__iyi_main \(\)")


def main():
    work = Path(tempfile.mkdtemp(prefix="iyi-debug-info"))
    source = work / "shape.iyi"
    source.write_text(FIXTURE)
    binary = work / ("shape" + (EXE if TOOL else ""))

    built = build(source, binary, "--debug")
    # A compiler that dies here dies on a signal, and "exit code -6" is
    # the difference between "it refused" and "it aborted".
    step("a program builds with --debug", built.returncode == 0,
         f"exit {built.returncode}" +
         (f": {(built.stderr or built.stdout).strip()[:120]}"
          if built.returncode != 0 else ""))

    if built.returncode == 0:
        if not OTHER:
            ran = subprocess.run([str(binary)], capture_output=True, text=True)
            step("and runs", ran.stdout.strip() == "12",
                 f"printed {ran.stdout.strip()!r}, wanted '12'")

        found = described(work, "shape")
        step("and describes the program's variables and fields",
             len(found) == len(NAMED),
             f"{found}, wanted {[name[:-1].decode() for name in NAMED]}")
        # What the step above reads is not in every program.
        build(source, work / ("lines" + (EXE if TOOL else "")))
        lines = (work / "lines").exists() or (work / "lines.exe").exists()
        step("a build without --debug describes neither",
             lines and not described(work, "lines"),
             f"built: {lines}, {described(work, 'lines')}")

    if PORT:
        port_steps(work, binary if built.returncode == 0 else None)
        return finish(work)

    # The offsets, from the compiler's own IR.
    emitted = build(source, work / "shape-ir", "--debug", "--emit", "llvm-ir", cwd=work)
    listing = next(iter(sorted(work.glob("*.ll"))), None)
    if emitted.returncode != 0 or listing is None:
        step("the field offsets are iyi's, not Crystal's", False,
             f"--emit llvm-ir exited {emitted.returncode} and wrote no .ll")
    else:
        text = listing.read_text()
        found = {}
        for line in text.split("\n"):
            if "DW_TAG_member" not in line:
                continue
            name = re.search(r'name: "(\w+)"', line)
            if not name or name.group(1) not in WANTED:
                continue
            offset = re.search(r"offset: (\d+)", line)
            found[name.group(1)] = int(offset.group(1)) if offset else 0
        step("the field offsets are iyi's, not Crystal's", found == WANTED,
             f"{found}, wanted {WANTED}")

    samples_step(work)
    # And where there is a debugger, what it reads. gdb reads DWARF, and a
    # Windows binary's debug information is CodeView, in the PDB the MSVC
    # linker writes beside it: the gdb a Windows PATH offers (mingw's) found
    # the program and read none of its variables, which is a fact about gdb.
    debugger = shutil.which("gdb")
    if sys.platform == "win32":
        print("debug info ---- gdb reads DWARF and this binary carries "
              "CodeView, so what a debugger reads goes unchecked here; the "
              "offsets above are the claim")
    elif not debugger or built.returncode != 0:
        print("debug info ---- no gdb here, so what a debugger reads goes "
              "unchecked; the offsets above are the claim")
    else:
        session = subprocess.run(
            [debugger, "-q", "-batch", "-ex", "break shape.iyi:17",
             "-ex", "run", "-ex", "print *shape", str(binary)],
            capture_output=True, text=True, cwd=work, timeout=120)
        said = session.stdout
        step("a debugger reads the values the program set",
             "width = 3" in said and "height = 4" in said,
             said.strip().split("\n")[-1][:90])
    return finish(work)


def samples_step(work):
    # Every sample, because "every program" is the claim the abort broke.
    samples = sorted((REPO / "samples/iyi").glob("*.iyi"))
    if "--one" in sys.argv[1:]:
        samples = samples[:1]
    broken = []
    for sample in samples:
        out = work / (sample.stem + ".bin")
        result = build(sample, out, "--debug")
        if result.returncode != 0:
            broken.append(f"{sample.name} ({result.returncode})")
    step("every sample builds with --debug", not broken,
         f"{len(samples)} samples" if not broken
         else f"{len(broken)}: {', '.join(broken[:4])}")


def finish(work):
    shutil.rmtree(work, ignore_errors=True)

    if FAILURES:
        print(f"debug info: {len(FAILURES)} step(s) failed: "
              f"{', '.join(FAILURES)}")
        return 1
    print("debug info: --debug builds, and the fields are where the object "
          "keeps them")
    return 0


if __name__ == "__main__":
    sys.exit(main())
