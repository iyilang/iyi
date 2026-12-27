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
`--port` asks for all of that, out of the program's own DWARF (bench/lib/
dwarf_info.py) and, where there is a gdb, of gdb. `--tool` says that the
compiler is the native tool the back end's gates build
(src/compiler/tools/compile_native.iyi), which has a command line of its own.

Teeth: against the commit before the fix, step 1 aborts here and step 3
reads 32/64/96 where it wants 0/32/64.

No external tool is needed. The offsets are read out of the LLVM IR the
compiler itself emits (`--emit llvm-ir`), because a gate that depends on
`llvm-dwarfdump` being in the image is a gate that quietly skips.
"""

import os
import re
import shutil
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
FEATURES = REPO / "bench/fixtures/debug_info/shapes.iyi"


def build(source, out, *flags, cwd=REPO):
    target = ["--target", "x86_64-unknown-linux-gnu"] if sys.platform == "linux" else []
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

def port_steps(work, shape):
    from lib.dwarf_info import Dwarf

    def read(binary):
        """The DWARF of a program, or of what the link wrote beside it on darwin."""
        beside = Path(f"{binary}.dwarf")
        return Dwarf((beside if beside.exists() else binary).read_bytes())

    if shape:
        fields = read(shape).units[0].named("struct", "Shape")
        found = {field.name: field.offset for field in fields.direct("member")} if fields else {}
        wanted = {name: bits // 8 for name, bits in WANTED.items()}
        step("the field offsets are iyi's, not Crystal's", {name: found.get(name) for name in wanted} == wanted, f"{found}")

    binary = work / "features"
    built = build(FEATURES, binary, "--debug")
    step("a program of every kind of type builds", built.returncode == 0, (built.stderr or built.stdout).strip()[:200])
    if built.returncode != 0:
        return
    ran = subprocess.run([str(binary)], capture_output=True, text=True)
    step("and runs", ran.stdout.split() == ["161", "168", "42", "2"], ran.stdout.strip()[:90])
    dwarf = read(binary)
    unit = dwarf.units[0]
    described_steps(dwarf, unit)
    debugger = shutil.which("gdb")
    if debugger and sys.platform == "linux":
        debugger_steps(debugger, binary, work)
    elif sys.platform == "darwin" and shutil.which("lldb"):
        lldb_steps(binary, work)
    else:
        print("debug info ---- no gdb or lldb here, so what a debugger reads goes unchecked; the entries above are the claim")
    if "--one" not in sys.argv[1:]:
        samples_step(work)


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


def marked_lines():
    return {line.rsplit("# ", 1)[1]: k + 1 for k, line in enumerate(FEATURES.read_text().split("\n")) if "# in-" in line or "# at-" in line}


def says(name, answers, *wanted):
    missing = [want for answer, want in zip(answers, wanted) if not re.search(want, answer, re.S)]
    step(name, not missing, f"wanted {missing[0]!r} in {answers}"[:700] if missing else "")


def lldb_steps(binary, work):
    """What lldb reads there, by the `.dwarf` beside the program."""
    # Without this right only a person at the machine may let lldb start the program.
    right = work / "right.plist"
    right.write_text('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>')
    subprocess.run(["codesign", "-s", "-", "-f", "--entitlements", str(right), str(binary)], check=True, capture_output=True)
    lines = marked_lines()

    def ask(where, *questions, passes=0):
        place = f"breakpoint set -f {FEATURES.name} -l {lines[where]}" if where in lines else f"breakpoint set -n {where}"
        words = ["target symbols add " + str(binary) + ".dwarf", "settings set interpreter.stop-command-source-on-error false", place, "run"]
        words += ["continue"] * passes
        for question in questions:
            words += ["script print('<<<')", question]
        script = work / "asked"
        script.write_text("\n".join(words) + "\n")
        session = subprocess.run(["lldb", "-b", "-s", str(script), str(binary)], capture_output=True, text=True, cwd=work, timeout=300)
        parts = [part.replace("(lldb) script print('", "").strip() for part in re.split(r"(?m)^<<<$", session.stdout)[1:]]
        return parts + [session.stderr.strip()] * (len(questions) - len(parts))

    says("lldb: a stop at a function has its arguments", ask("tour", "frame variable", "p *text"),
         r"text = 0x\w+\n.*color = Green\n.*point = \{\s*x = 6\s*y = 4\.5\s*\}.*none = \{\s*type_id = Nil", r'length = 4, c = "rect"')
    says("lldb: locals of every kind", ask("in-tour", "frame variable", "p *(Dog *) beast", "p list->buffer[1]", "p Holder::made"),
         r"word = \{\s*type_id = String.*count = \{\s*type_id = Int32\s*union = \{\s*Int32 = 2.*pair = \{\s*\[0\] = 7.*named = \(left = 1\.5, right = true\).*total = 161", "legs = 4.*name = 0x", r"\b20\b", r"\b41\b")
    says("lldb: a block's names are its own", ask("in-inner", "frame variable", passes=3), r"times = 2\n.* i = 100\n.* seen = 25\n.* i = 1\n.* j = 2\n.* i = 9$")
    says("lldb: a closure reads what it captured", ask("in-closure", "frame variable"), r"k = 4\n.*base = 3")


def debugger_steps(debugger, binary, work):
    """What gdb reads at the lines FEATURES marks."""
    lines = marked_lines()

    def ask(where, *questions, passes=0):
        """gdb's answers at the *passes*-th arrival at a line, or at a function's first statement."""
        place = f"{FEATURES.name}:{lines[where]}" if where in lines else where
        words = [debugger, "-q", "-batch", "-ex", "set debuginfod enabled off", "-ex", "break " + place, "-ex", "run"]
        words += [word for _ in range(passes) for word in ("-ex", "continue")]
        for question in questions:
            words += ["-ex", "echo \\n<<<\\n", "-ex", question]
        session = subprocess.run([*words, str(binary)], capture_output=True, text=True, cwd=work, timeout=120, env=dict(os.environ, LC_ALL="C"))
        parts = [part.strip() for part in session.stdout.split("<<<")[1:]]
        return parts + [""] * (len(questions) - len(parts))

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
    binary = work / "shape"

    built = build(source, binary, "--debug")
    # A compiler that dies here dies on a signal, and "exit code -6" is
    # the difference between "it refused" and "it aborted".
    step("a program builds with --debug", built.returncode == 0,
         f"exit {built.returncode}" +
         (f": {(built.stderr or built.stdout).strip()[:120]}"
          if built.returncode != 0 else ""))

    if built.returncode == 0:
        ran = subprocess.run([str(binary)], capture_output=True, text=True)
        step("and runs", ran.stdout.strip() == "12",
             f"printed {ran.stdout.strip()!r}, wanted '12'")

        found = described(work, "shape")
        step("and describes the program's variables and fields",
             len(found) == len(NAMED),
             f"{found}, wanted {[name[:-1].decode() for name in NAMED]}")
        # What the step above reads is not in every program.
        build(source, work / "lines")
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
