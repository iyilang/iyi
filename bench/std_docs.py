#!/usr/bin/env python3
"""Holds the standard library's documentation to what doc/STD_DOCS.md promises.

    python3 bench/std_docs.py                  # every module under src/std
    python3 bench/std_docs.py std/set json     # some modules
    python3 bench/std_docs.py --only coverage  # coverage, lint, examples
    python3 bench/std_docs.py --list std/set   # every undocumented item
    python3 bench/std_docs.py --anchors std/set  # also: the strings bench/ patches are intact
    python3 bench/std_docs.py --self-test      # the gate catches what it must

Three checks, each per module:

  * coverage: every item `iyi doc` prints - a function, macro, type, nested
    type, method, impl method or a method added to another module's type -
    has a doc comment above it, and the module has a header comment above
    its `module` line. What `iyi doc` prints is the reference a reader and
    an agent get, so it is what is counted: a comment the surface drops is
    not documentation.
  * lint: no doc comment carries what belongs to the maintainers - SPEC.md
    or its section numbers, a design rule (`R-2`), a repository path
    (`src/...`, `bench/...`), an `iyi:` note, a divider - and every fence
    is closed. Those go in an ordinary comment inside the body.
  * examples: every ```iyi block of a doc comment compiles and runs, and
    every line written `expr # => value` has `expr.inspect == "value"`. A
    block fenced ```iyi compile is type-checked and not run (network,
    servers, clocks). One program per module: each block is a module of its
    own, imported in order, so their names do not meet and a module of
    examples costs one compile. A compile error is reported at the line of
    the doc comment it came from (`#<loc:...>`); when the program does not
    compile, each block is checked alone so every broken one is named.

The compiler is $IYI, else bin/iyi. IYI_PATH is set to this tree's src, so
the library documented is the one in this checkout. STD_DOCS_JOBS caps how
many modules are checked at once (default 4).
"""

from __future__ import annotations

import argparse
import concurrent.futures
import contextlib
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field

try:
    import fcntl
except ImportError:  # Windows: no shared slots
    fcntl = None

REPO = pathlib.Path(__file__).resolve().parent.parent
SRC = REPO / "src"

# A declaration line of `iyi doc`'s output that carries a doc comment when
# it has one. Reopened types (`struct ::Float64`) and impl headers are
# rendered without one, and enum members, constants and associated types
# (`type Elem`) are lines under their type, so none of those is counted.
ITEM = re.compile(
    r"^(?:(?:pub|protected|private|abstract)\s+)*"
    r"(?:def|macro|class|struct|enum|trait|alias|module|annotation|lib)\s"
)
PUB_TYPE = re.compile(r"^pub\s+type\s")
REOPENED = re.compile(r"^(?:(?:abstract)\s+)?(?:class|struct|module|enum)\s+::")

# What a reader of the reference is not the audience for.
LINT = [
    (re.compile(r"SPEC\.md|AI_FIRST\.md|PARALLEL_PLAN\.md|GC_DESIGN\.md"), "a design document"),
    (re.compile(r"(?<![\w.])(?:I{1,3}|IV|VI{0,3})\.\d+(?:\.\d+)*[a-z]?\b"), "a SPEC.md section number"),
    (re.compile(r"(?<![\w-])R-\d+[a-z]?\b"), "a design rule number"),
    (re.compile(r"(?<![\w/.])(?:src|bench|spec|samples|scripts)/[\w./-]+"), "a repository path"),
    (re.compile(r"^iyi:"), "an `iyi:` maintainer note"),
    (re.compile(r"──|^-{3,}|^={3,}"), "a divider"),
    (re.compile(r"\b(?:TODO|FIXME|XXX)\b"), "a work note"),
]

FENCE_OPEN = re.compile(r"^```(\S*)(?:\s+(\S+))?\s*$")
FENCE_CLOSE = re.compile(r"^```\s*$")
COMMENT = re.compile(r"^(\s*)#(?: |$)")
EXPECT = re.compile(r"^(?P<indent>\s*)(?P<expr>.*?\S)\s+# => (?P<value>.*\S)\s*$")
ASSIGN = re.compile(r"^(?P<name>[a-z_][A-Za-z0-9_]*)\s*=(?![=~>])\s*(?P<value>.+)$")
IMPORT = re.compile(r"^import\s")


@dataclass
class Report:
    module: str
    problems: list[str] = field(default_factory=list)
    items: int = 0
    documented: int = 0
    undocumented: list[str] = field(default_factory=list)
    examples: int = 0


@dataclass
class Block:
    line: int  # the first code line's number in the source
    mode: str  # "run" or "compile"
    lines: list[tuple[int, int, str]]  # (source line, column of text, text)


def compiler() -> str:
    return os.environ.get("IYI") or str(REPO / "bin" / "iyi")


def env_for(roots: list[pathlib.Path]) -> dict[str, str]:
    env = dict(os.environ)
    env["IYI_PATH"] = os.pathsep.join(str(root) for root in roots)
    return env


@contextlib.contextmanager
def slot():
    """One of STD_DOCS_SLOTS compiler slots shared by every run of this script
    on the machine, when STD_DOCS_SLOTS is set: several people documenting at
    once each start their own runs, and a compile of std/http with std/tls
    peaks at 600 MB."""
    count = int(os.environ.get("STD_DOCS_SLOTS", "0"))
    if count <= 0 or fcntl is None:
        yield
        return
    directory = pathlib.Path(tempfile.gettempdir()) / "std-docs-slots"
    directory.mkdir(exist_ok=True)
    while True:
        for index in range(count):
            handle = open(directory / f"slot{index}", "w")
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError:
                handle.close()
                continue
            try:
                yield
            finally:
                handle.close()
            return
        time.sleep(0.2)


def run_iyi(args: list[str], roots, cwd, timeout=600) -> subprocess.CompletedProcess:
    with slot():
        return subprocess.run(
            [compiler(), *args], capture_output=True, text=True, env=env_for(roots), cwd=cwd, timeout=timeout
        )


# ---------------------------------------------------------------------------
# coverage and lint, over what `iyi doc` prints
# ---------------------------------------------------------------------------


def surface(module: str, roots: list[pathlib.Path], cwd: pathlib.Path) -> tuple[str | None, str]:
    proc = run_iyi(["doc", module], roots, cwd)
    if proc.returncode != 0:
        return None, (proc.stderr or proc.stdout).strip()
    return proc.stdout, ""


def header_comment(source: pathlib.Path) -> list[str]:
    """The module's overview: every comment line above the `module` line, a
    blank line between them a paragraph break - what the site reads as the
    module's introduction, and what the compiler carries in the artifact
    (`Compiler.module_doc_of`) and `iyi doc` prints under the module line."""
    header: list[str] = []
    for line in source.read_text().splitlines():
        if line.startswith("module "):
            while header and not header[-1].strip():
                header.pop()
            return header
        if COMMENT.match(line):
            header.append(COMMENT.sub("", line, count=1))
        elif not line.strip() and header:
            header.append("")
    return []


def lint_doc(doc: list[str], where: str, report: Report) -> None:
    fenced = False
    if doc and doc[0].strip() == "":
        report.problems.append(f"{where}: the doc comment starts with a blank line")
    for text in doc:
        if FENCE_OPEN.match(text) and not fenced:
            fenced = True
            continue
        if fenced:
            if FENCE_CLOSE.match(text):
                fenced = False
            continue
        for pattern, what in LINT:
            if pattern.search(text):
                report.problems.append(f"{where}: {what} in a doc comment: {text.strip()}")
    if fenced:
        report.problems.append(f"{where}: a ``` fence is not closed")


def check_surface(module: str, source: pathlib.Path, roots, cwd, report: Report, do_coverage: bool, do_lint: bool) -> None:
    header = header_comment(source)
    if do_coverage and not any(line.strip() for line in header):
        report.problems.append(f"{module}: no header comment above the `module` line")
    if do_lint:
        lint_doc(header, f"{module} (header)", report)

    text, error = surface(module, roots, cwd)
    if text is None:
        report.problems.append(f"{module}: `iyi doc` failed: {error}")
        return
    doc: list[str] = []
    for raw in text.splitlines()[1:]:
        line = raw.strip()
        if line.startswith("#"):
            doc.append(re.sub(r"^# ?", "", line))
            continue
        if line and (ITEM.match(line) or PUB_TYPE.match(line)) and not REOPENED.match(line):
            # A type with no constructor of its own is listed with the one the
            # compiler gives it, `def initialize`, which has no line in the
            # source to document; a zero-argument constructor needs no words.
            if line == "def initialize" and not doc:
                continue
            report.items += 1
            if doc:
                report.documented += 1
                if do_lint:
                    lint_doc(doc, f"{module}: {line}", report)
            else:
                report.undocumented.append(line)
        doc = []
    if do_coverage and report.undocumented:
        report.problems.append(
            f"{module}: {len(report.undocumented)} of {report.items} items have no doc comment"
            + "".join(f"\n    {item}" for item in report.undocumented[:20])
            + (f"\n    ... and {len(report.undocumented) - 20} more (--list)" if len(report.undocumented) > 20 else "")
        )


# ---------------------------------------------------------------------------
# examples
# ---------------------------------------------------------------------------


def blocks_of(source: pathlib.Path, report: Report) -> list[Block]:
    blocks: list[Block] = []
    current: Block | None = None
    for number, line in enumerate(source.read_text().splitlines(), 1):
        match = COMMENT.match(line)
        if not match:
            if current is not None:
                report.problems.append(f"{source.name}:{current.line - 1}: a ```iyi fence is not closed")
                current = None
            continue
        prefix = len(match.group(0))
        text = line[prefix:]
        if current is None:
            opening = FENCE_OPEN.match(text)
            if opening and opening.group(1) == "iyi":
                flag = opening.group(2)
                if flag not in (None, "compile"):
                    report.problems.append(f"{source.name}:{number}: unknown fence flag `{flag}` (```iyi or ```iyi compile)")
                current = Block(number + 1, "compile" if flag == "compile" else "run", [])
            continue
        if FENCE_CLOSE.match(text):
            blocks.append(current)
            current = None
            continue
        current.lines.append((number, prefix + 1, text))
    return blocks


CHECK_MODULE = """module {root}/check

# Prints a mismatch for bench/std_docs.py to report; the program goes on, so
# every wrong `# =>` of a module is named in one run.
pub def doc_check(actual : String, expected : String, where : String) : Nil
  return if actual == expected
  STDOUT.puts "DOCEX-MISMATCH #{{where}}: expected #{{expected}}, got #{{actual}}"
end
"""


def block_module(root: str, index: int, block: Block, source: pathlib.Path) -> str:
    imports: list[str] = []
    body: list[str] = []
    # Relative to the repository, not absolute: a file under IYI_PATH is the
    # module that path names, and an example's `enum` declared "in" the std
    # file was refused as that module's type, not imported here (R-1).
    # Not `is_relative_to`: the archive's job runs this with Ubuntu 20.04's Python 3.8.
    path = (source.relative_to(REPO) if REPO in source.parents else pathlib.Path(source.name)).as_posix()
    annotations: list[str] = []
    # The compiler asks the file a location names whether it is marked
    # `@[Unsafe]`, so a block that marks itself is left at its own lines.
    located = not any(text.startswith("@[") for _, _, text in block.lines)
    for number, column, text in block.lines:
        stripped = text.strip()
        if IMPORT.match(stripped) and text == stripped:
            imports.append(stripped)
            continue
        # A module annotation (`@[Unsafe("...")]`) the example opens with is
        # its file's, written above the `module` line the gate supplies.
        if text.startswith("@[") and not body:
            annotations.append(stripped)
            continue
        pragma = f'#<loc:"{path}",{number},{column}>' if located else ""
        expect = EXPECT.match(text)
        if expect and not stripped.startswith("#"):
            expr = expect.group("expr").strip()
            value = expect.group("value")
            where = f"{source.name}:{number}"
            literal = '"' + value.replace("\\", "\\\\").replace('"', '\\"').replace("#{", "\\#{") + '"'
            assign = ASSIGN.match(expr)
            indent = expect.group("indent")
            if assign:
                body.append(f"{pragma}{indent}{expr}")
                subject = assign.group("name")
            else:
                subject = f"({expr})"
                body.append(f'{pragma}{indent}doc_check({subject}.inspect, {literal}, "{where}")')
                continue
            body.append(f"{indent}doc_check({subject}.inspect, {literal}, \"{where}\")")
            continue
        body.append(f"{pragma}{text}" if stripped else "")
    lines = [*annotations, f"module {root}/b{index}", f"import {root}/check::{{doc_check}}", *imports]
    lines.append(f'STDOUT.puts "DOCEX-BLOCK {index} {source.name}:{block.line}"')
    lines.extend(body)
    return "\n".join(lines) + "\n"


def write_program(work: pathlib.Path, root: str, blocks: list[tuple[int, Block]], source: pathlib.Path) -> pathlib.Path:
    directory = work / root
    if directory.exists():
        shutil.rmtree(directory)
    directory.mkdir(parents=True)
    (directory / "check.iyi").write_text(CHECK_MODULE.format(root=root))
    for index, block in blocks:
        (directory / f"b{index}.iyi").write_text(block_module(root, index, block, source))
    main = work / f"{root.replace('/', '_')}_main.iyi"
    imports = "".join(f"import {root}/b{index}\n" for index, _ in blocks)
    main.write_text(f"module {root.replace('/', '_')}_main\n{imports}STDOUT.puts \"DOCEX-END\"\n")
    return main


def compile_error(output: str) -> str:
    """The located part of a compiler error, without the excerpt of the real
    file a `#<loc:...>` line number points the excerpt at."""
    where = re.search(r"^In (\S+:\d+:\d+)", output, re.M)
    error = re.search(r"^Error: .*", output, re.M)
    lines = []
    if where:
        lines.append(where.group(1))
    if error:
        lines.append(error.group(0))
    return " ".join(lines) if lines else output.strip()[-2000:]


def check_examples(module: str, source: pathlib.Path, roots, report: Report, work: pathlib.Path) -> None:
    blocks = blocks_of(source, report)
    report.examples = len(blocks)
    if not blocks:
        return
    slug = "docex_" + re.sub(r"\W", "_", module)
    roots = [work, *roots]
    for mode in ("run", "compile"):
        chosen = [(i, b) for i, b in enumerate(blocks) if b.mode == mode]
        if not chosen:
            continue
        root = f"{slug}_{mode}"
        main = write_program(work, root, chosen, source)
        if mode == "run":
            proc = run_iyi(["run", str(main)], roots, work)
        else:
            proc = run_iyi(["check", str(main)], roots, work)
        output = proc.stdout + proc.stderr
        if mode == "run" and "DOCEX-BLOCK" in proc.stdout:
            for line in proc.stdout.splitlines():
                if line.startswith("DOCEX-MISMATCH "):
                    report.problems.append(f"{module}: {line[len('DOCEX-MISMATCH '):]}")
            if proc.returncode != 0 or "DOCEX-END" not in proc.stdout:
                started = [line for line in proc.stdout.splitlines() if line.startswith("DOCEX-BLOCK ")]
                last = started[-1].split()[-1] if started else "?"
                report.problems.append(f"{module}: the example at {last} failed while running:\n    "
                                       + "\n    ".join(output.strip().splitlines()[-12:]))
            continue
        if proc.returncode == 0:
            continue
        # The program did not compile: check each block alone, so every
        # broken one is named and not only the first the compiler met.
        named = False
        for index, block in chosen:
            alone = write_program(work, f"{root}_alone{index}", [(index, block)], source)
            single = run_iyi(["check", str(alone)], roots, work)
            if single.returncode != 0:
                named = True
                report.problems.append(f"{module}: the example at {source.name}:{block.line} does not compile: "
                                       + compile_error(single.stdout + single.stderr))
        if not named:
            report.problems.append(f"{module}: the examples do not compile together: {compile_error(output)}")


# ---------------------------------------------------------------------------
# driver
# ---------------------------------------------------------------------------


def check_module(module: str, source: pathlib.Path, roots, checks: set[str], base: str | None = None) -> Report:
    report = Report(module)
    with tempfile.TemporaryDirectory(prefix="std-docs-") as tmp:
        work = pathlib.Path(tmp)
        if "coverage" in checks or "lint" in checks:
            check_surface(module, source, roots, work, report, "coverage" in checks, "lint" in checks)
        if "examples" in checks:
            try:
                check_examples(module, source, roots, report, work)
            except subprocess.TimeoutExpired:
                report.problems.append(f"{module}: the examples took longer than ten minutes")
        if base is not None:
            check_anchors(module, source, base, report)
    return report


# Each quote kind on its own pass: a bash gate quotes its Python in double
# quotes, and the `'old'` inside is the string that has to be found.
STRINGS = [re.compile(r"'(?:[^'\\\n]|\\.)*'"), re.compile(r'"(?:[^"\\\n]|\\.)*"')]


def check_anchors(module: str, source: pathlib.Path, base: str, report: Report) -> None:
    """Every string a gate quotes from the module's source at *base* is still
    in it. The exercises prove their checks bite by patching the library
    (`src.replace('old', 'new')`); a doc edit that splits or rewords `old`
    leaves a broken copy that no longer breaks, and the exercise fails long
    after the edit, at "the patch did not apply". This finds it in a second."""
    relative = source.relative_to(REPO).as_posix()
    shown = subprocess.run(["git", "show", f"{base}:{relative}"], capture_output=True, cwd=REPO)
    if shown.returncode != 0:
        return
    before = shown.stdout.decode("utf-8", "replace")
    after = source.read_text()
    name = relative.removeprefix("src/")
    missing: dict[str, str] = {}
    gates = [*REPO.glob("bench/**/*.sh"), *REPO.glob("bench/**/*.py"), *REPO.glob("spec/**/*.cr")]
    for gate in gates:
        if not gate.is_file():
            continue
        text = gate.read_text(errors="replace")
        if name not in text and name.removesuffix(".iyi") not in text:
            continue
        for match in (match for pattern in STRINGS for match in pattern.finditer(text)):
            literal = match.group(0)[1:-1]
            literal = re.sub(r"\\(.)", lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), literal)
            if len(literal) >= 10 and literal in before and literal not in after:
                line = text.count("\n", 0, match.start()) + 1
                missing.setdefault(literal, f"{gate.relative_to(REPO)}:{line}")
    for literal, where in missing.items():
        report.problems.append(f"{module}: {where} quotes text the edit changed: {literal!r}")


def std_modules(names: list[str]) -> list[tuple[str, pathlib.Path]]:
    if not names:
        return [(f"std/{p.stem}", p) for p in sorted((SRC / "std").glob("*.iyi"))]
    found = []
    for name in names:
        stem = name.removeprefix("std/").removesuffix(".iyi").rpartition("/")[2]
        path = SRC / "std" / f"{stem}.iyi"
        if not path.is_file():
            sys.exit(f"std_docs: no module std/{stem} ({path} is not a file)")
        found.append((f"std/{stem}", path))
    return found


def run(modules, roots, checks: set[str], jobs: int, listing: bool, base: str | None = None) -> int:
    failed = 0
    items = documented = examples = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as pool:
        futures = [pool.submit(check_module, name, path, roots, checks, base) for name, path in modules]
        for future in futures:
            report = future.result()
            items += report.items
            documented += report.documented
            examples += report.examples
            status = "ok" if not report.problems else "FAIL"
            parts = []
            if "coverage" in checks or "lint" in checks:
                parts.append(f"{report.documented}/{report.items} documented")
            if "examples" in checks:
                parts.append(f"{report.examples} example blocks")
            print(f"{status:4} {report.module}: {', '.join(parts) or 'checked'}", flush=True)
            for problem in report.problems:
                print(f"     {problem}", flush=True)
            if listing:
                for item in report.undocumented:
                    print(f"     undocumented: {item}")
            failed += bool(report.problems)
    if "coverage" in checks and items:
        print(f"\n{documented}/{items} items documented ({100 * documented / items:.1f}%), "
              f"{examples} example blocks, {failed} of {len(modules)} modules failing")
    return 1 if failed else 0


# ---------------------------------------------------------------------------
# self-test: each kind of defect is caught, and a clean module passes
# ---------------------------------------------------------------------------

DEMO = '''# Demo: a module the gate's self-test documents.
#
# ```iyi
# import docgate/demo::{twice}
#
# twice(2) # => 4
# ```
module docgate/demo

# Doubles *x*.
#
# ```iyi
# import docgate/demo::{twice}
#
# twice(21) # => 42
# words = ["a", "b"].map { |w| w * 2 } # => ["aa", "bb"]
# words.size # => 2
# ```
pub def twice(x : Int32) : Int32
  x * 2
end

# A counter.
pub class Counter
  # Starts at zero.
  def initialize
    @count = 0
  end

  # How many times `bump` was called.
  #
  # ```iyi compile
  # import docgate/demo::{Counter}
  #
  # Counter.new.count # => 0
  # ```
  def count : Int32
    @count
  end
end
'''

MUTANTS = [
    ("a def without its doc", "# Doubles *x*.\n#\n# ```iyi\n# import docgate/demo::{twice}\n#\n# twice(21) # => 42\n"
     "# words = [\"a\", \"b\"].map { |w| w * 2 } # => [\"aa\", \"bb\"]\n# words.size # => 2\n# ```\npub def twice",
     "pub def twice", "have no doc comment"),
    ("a method without its doc", "  # How many times `bump` was called.\n  #\n  # ```iyi compile\n"
     "  # import docgate/demo::{Counter}\n  #\n  # Counter.new.count # => 0\n  # ```\n", "", "have no doc comment"),
    ("a module without its header", "# Demo: a module the gate's self-test documents.\n#\n# ```iyi\n"
     "# import docgate/demo::{twice}\n#\n# twice(2) # => 4\n# ```\n", "", "no header comment"),
    ("a wrong `# =>`", "twice(21) # => 42", "twice(21) # => 41", "expected 41, got 42"),
    ("a wrong `# =>` on an assignment", "# words.size # => 2", "# words.size # => 3", "expected 3, got 2"),
    ("an example that does not compile", "twice(21) # => 42", "twice(\"21\") # => 42", "does not compile"),
    ("a compile-only example that does not compile", "Counter.new.count # => 0", "Counter.new.countt", "does not compile"),
    ("an example that raises", "# twice(21) # => 42\n", "# raise \"boom\"\n", "failed while running"),
    ("a SPEC.md reference", "# Starts at zero.", "# Starts at zero (SPEC.md III.4).", "a design document"),
    ("a repository path", "# A counter.", "# A counter, as bench/counter.sh counts.", "a repository path"),
    ("an `iyi:` note", "# A counter.", "# iyi: a counter.", "maintainer note"),
    ("an unclosed fence", "# twice(2) # => 4\n# ```\n", "# twice(2) # => 4\n", "not closed"),
]


def self_test(jobs: int) -> int:
    failures = 0
    with tempfile.TemporaryDirectory(prefix="std-docs-self-") as tmp:
        root = pathlib.Path(tmp)
        source = root / "docgate" / "demo.iyi"
        source.parent.mkdir()
        roots = [SRC, root]
        checks = {"coverage", "lint", "examples"}

        def attempt(text: str) -> Report:
            source.write_text(text)
            return check_module("docgate/demo", source, roots, checks)

        report = attempt(DEMO)
        if report.problems or report.documented != report.items or report.examples != 3:
            print("FAIL the clean module does not pass:", *report.problems, sep="\n    ")
            print(f"     {report.documented}/{report.items} documented, {report.examples} examples")
            failures += 1
        else:
            print(f"ok   the clean module passes ({report.items} items, {report.examples} examples)")
        for label, old, new, expected in MUTANTS:
            if old not in DEMO:
                print(f"FAIL {label}: the mutation does not apply")
                failures += 1
                continue
            report = attempt(DEMO.replace(old, new, 1))
            text = "\n".join(report.problems)
            if expected in text:
                print(f"ok   {label} is caught")
            else:
                print(f"FAIL {label} is not caught; problems were:\n    " + (text or "(none)"))
                failures += 1
    return 1 if failures else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("modules", nargs="*", help="std modules, `std/set` or `set`; all by default")
    parser.add_argument("--only", default="coverage,lint,examples", help="comma-separated checks")
    parser.add_argument("--list", action="store_true", help="print every undocumented item")
    parser.add_argument("--anchors", action="store_true",
                        help="also check that every string a gate quotes from a module at --base "
                             "is still in it")
    parser.add_argument("--base", default="origin/master", help="the ref --anchors compares with")
    parser.add_argument("--self-test", action="store_true", help="prove each kind of defect is caught")
    parser.add_argument("-j", "--jobs", type=int, default=int(os.environ.get("STD_DOCS_JOBS", "4")))
    args = parser.parse_args()

    if args.self_test:
        return self_test(args.jobs)
    checks = set(args.only.split(",")) - {""}
    unknown = checks - {"coverage", "lint", "examples"}
    if unknown:
        parser.error(f"unknown check {', '.join(sorted(unknown))}")
    base = None
    if args.anchors:
        if subprocess.run(["git", "rev-parse", "--verify", "--quiet", f"{args.base}^{{commit}}"],
                          capture_output=True, cwd=REPO).returncode != 0:
            parser.error(f"--base {args.base} is not a commit")
        base = args.base
    return run(std_modules(args.modules), [SRC], checks, max(1, args.jobs), args.list, base)


if __name__ == "__main__":
    sys.exit(main())
