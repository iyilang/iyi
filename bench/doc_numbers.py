#!/usr/bin/env python3
"""Fails when a number the docs state as current has drifted from the tree.

The docs quote sizes as facts a reader can check, and the convention is
`wc -l` (README says so where it first quotes one). Three times now a number
has gone stale without anyone noticing: PR #3 corrected a batch, the 0.2.0
merge left the prelude at 1,184 lines when it was 1,989, and the same figure
was repeated in eleven places across four files.

    python3 bench/doc_numbers.py          # check
    python3 bench/doc_numbers.py --list   # every occurrence found
    python3 bench/doc_numbers.py --json   # what the tree measures, for the site

Only CURRENT claims are checked. A release note saying "0.1.0 had a
1,184-line prelude" is a statement about the past and stays; the check looks
for the phrasings the docs use to describe the tree as it is now.

The same check holds the version literals in `src/compiler/command/driver.iyi`
to the files they copy, `src/IYI_VERSION` and `src/VERSION` (`version_pins`).

What this does NOT check is whether a sentence is true, only whether a number
matches what the tree measures. `bench/identity_floor.py` is the same idea for
a different kind of claim.
"""

from __future__ import annotations

import pathlib
import re
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent


def wc(paths) -> int:
    return sum(len(p.read_text().splitlines()) for p in paths)


def upstream_missing() -> int:
    """How many sources under src/ that crystal-upstream.lock lists are not in this tree.

    git does not track them: `scripts/crystal-upstream.sh ensure`, which make
    runs, puts them there. In a worktree nobody has built, `bang_names` counted
    17 names against 50, and the check said README had drifted.
    """
    rows = (REPO / "crystal-upstream.lock").read_text().splitlines()
    paths = [row.split("\t", 1)[1] for row in rows if "\tsrc/" in row and row.endswith(".cr")]
    return sum(not (REPO / path).is_file() for path in paths)


def bang_names() -> int:
    """Distinct method names ending in `!` in Crystal's standard library.

    README says `!` propagates an error in iyi, so a Crystal method whose name
    ends in one cannot be called from a `.iyi` file, and quotes how many such
    names there are. `src/compiler/` is excluded because the compiler is not the
    standard library, and `__crystal_pseudo_!` is excluded because it is a
    compiler intrinsic rather than a name a person calls.
    """
    names: set[str] = set()
    for p in (REPO / "src").rglob("*.cr"):
        # By the path's parts, not its text: on Windows `str(p)` is spelled
        # with `\`, `"/compiler/"` matched nothing, and the compiler's own
        # names were counted - 60 there against 50 on Linux.
        if "compiler" in p.relative_to(REPO / "src").parts:
            continue
        try:
            text = p.read_text()
        except (UnicodeDecodeError, OSError):
            continue
        for m in re.finditer(r"^\s*def\s+([a-z_][A-Za-z0-9_]*!)", text, re.M):
            names.add(m.group(1))
    names.discard("__crystal_pseudo_!")
    return len(names)


def generated_project_lines() -> int:
    """What `bench/incremental/generate_project.py` writes, as iyi.

    The edit-loop numbers are about a generated 30-module project and the docs
    quote its size. The generator is the authority, so it is asked rather than
    remembered: two places said 7,208 while it emitted 7,207.
    """
    import subprocess
    import tempfile

    with tempfile.TemporaryDirectory() as work:
        subprocess.run(
            [sys.executable, "bench/incremental/generate_project.py", work],
            cwd=REPO, capture_output=True, text=True, check=True,
        )
        return wc(sorted((pathlib.Path(work) / "iyi").rglob("*.iyi")))


# The spec files that exist because of iyi's own rules, named rather than
# globbed. A glob for "iyi" in the path is the obvious measure and it is wrong:
# the namespace rename moved a dozen of Crystal's tool specs under
# `spec/compiler/iyi/`, and counting those claims Crystal's testing as iyi's.
# `iyi_path_spec.cr`, `iyi-daemon_spec.cr` and `iyi/tools/unreachable_spec.cr`
# are the same trap wearing an iyi name: each is a Crystal spec that was renamed.
#
# A missing file raises rather than counting short, because a rename that this
# list does not follow would otherwise report a smaller number as though the
# specs had shrunk.
IYI_SPECS = (
    "spec/compiler/iyimod_spec.cr",             # the artifact format
    "spec/compiler/iyi_import_spec.cr",         # the import path
    "spec/compiler/iyi_derive_spec.cr",         # derive, R-5
    "spec/compiler/semantic/iyi_spec.cr",       # iyi's own semantics
    "spec/compiler/iyi/rx_spec.cr",             # the engine, differential
    "spec/compiler/formatter/iyi_formatter_spec.cr",  # `pub`, which Crystal has no word for
    "spec/compiler/object_header_spec.cr",      # the collector's header, GC_DESIGN.md Stage 1
    "spec/compiler/iyi/cache_dir_spec.cr",      # builds and rotations sharing one cache
)


def iyi_spec_lines() -> int:
    paths = []
    for rel in IYI_SPECS:
        path = REPO / rel
        if not path.exists():
            raise SystemExit(
                f"doc_numbers: {rel} is gone, so the spec count cannot be measured. "
                "If it moved, follow it here; the number is not allowed to shrink quietly."
            )
        paths.append(path)
    paths.extend((REPO / "test").rglob("*_test.iyi"))
    return wc(paths)


def measured() -> dict[str, int]:
    """The numbers, measured the way the docs say they are measured."""
    return {
        "prelude": wc(sorted((REPO / "src/iyi").glob("*.iyi"))),
        "prelude_library": prelude_library_lines(),
        # The platform floor the rule above excludes, and the library with it
        # still in: both are stated in SPEC.md beside the figure itself, so
        # that what the ceiling does not count is as visible as what it does.
        "platform_floor": platform_floor_lines(),
        "library_with_floor": library_with_floor_lines(),
        "std": wc(sorted((REPO / "src/std").glob("*.iyi"))),
        "compiler": wc(sorted((REPO / "src/compiler").rglob("*.cr"))),
        "samples": len(sorted((REPO / "samples/iyi").glob("*.iyi"))),
        "samples_roundtrip": samples_roundtrip(),
        # Bytes on disk, not lines: the docs quote the library's size as a
        # download, which is what a person unpacking the tarball sees.
        "prelude_kb": round(
            sum(p.stat().st_size for p in sorted((REPO / "src/iyi").glob("*.iyi"))) / 1024
        ),
        # The other half of that download, quoted the same way: the modules
        # `import std/...` resolves to, which the tarball shipped none of
        # until 0.12.0.
        "std_kb": round(
            sum(p.stat().st_size for p in sorted((REPO / "src/std").glob("*.iyi"))) / 1024
        ),
        "bang_names": bang_names(),
        "generated": generated_project_lines(),
        "spec_iyi": iyi_spec_lines(),
        "iyimod_format": iyimod_format(),
        # SPEC.md III.13's account of the marks: marked files, and the files
        # beside them, in each tree it names. std is counted with its
        # subdirectories (`std/eiy/process`), as `import std/...` resolves them.
        "unsafe_iyi": unsafe_marked(sorted((REPO / "src/iyi").glob("*.iyi"))),
        "safe_iyi": len(sorted((REPO / "src/iyi").glob("*.iyi")))
        - unsafe_marked(sorted((REPO / "src/iyi").glob("*.iyi"))),
        "unsafe_std": unsafe_marked(sorted((REPO / "src/std").rglob("*.iyi"))),
        "files_std": len(sorted((REPO / "src/std").rglob("*.iyi"))),
        "unsafe_bench": unsafe_marked(sorted((REPO / "bench").glob("*.iyi"))),
        "files_bench": len(sorted((REPO / "bench").glob("*.iyi"))),
        "unsafe_samples": unsafe_marked(sorted((REPO / "samples/iyi").glob("*.iyi"))),
    }


# The number iyi's own library is held under (SPEC.md I.4). It was the other
# language's 0.1.0 core library - 3,551 lines of core files plus 183 of fibers
# over pthreads - until the 0.18 collections and assertions took the library
# past it and the owner raised it to 4,650 rather than move them behind an
# import. The owner raised it again, to 4,683, for SPEC.md III.13's 33 lines:
# the mark above nine of the library's files, two `call:` promises, and
# `String#byte_at` and `String.new(Array(UInt8), start, count)`, the safe byte
# calls that let modules drop their marks. And to 4,689, for the six lines of
# `Pointer#==` (#165), which compares two pointers by the address they hold,
# the counterpart of #128's class `==`. And to 4,738, for the 49 lines that
# let `iyi test` read each named case's verdict, run the cases `--run` names,
# skip one written with `skip:` and keep what it hands a test away from the
# test's children, which only the test program can do. And to 4,763, owner
# approved 2026-11-21 for #212: the 26 lines `String#hash` grew as SipHash-1-3
# keyed per process - `Hash` lives in the prelude, so the keyed hash cannot
# sit behind an import. And to 4,785, owner approved 2026-11-22: the 22
# lines of `Array`'s buffer accessors (`Pointer#array_slot`, `array_at`,
# `array_put`) and its one-comparison index fast path, which let LLVM keep an
# array's size and buffer out of a loop and vectorise it (plb2 matmul 0.31x,
# sudoku 0.82x of 0.22.0). A check rather than a habit since the night
# Windows' floor walked 508 lines over it and nothing failed. And to 4,829,
# owner approved 2026-12-08 for #319: `times`, `odd?` and `even?` on `Int64`,
# `UInt8` and `UInt64` in one macro, and `String#split(String)` beside the
# `Char` form's own faster loop. And to 4,857, owner approved 2026-12-24:
# `Hash#dup` copies its arrays. And to 4,906, owner approved 2026-12-25:
# every number's `==` and `hash`, and the refusal of a comparison between two
# types of number nothing compares.
CEILING = 4_906


# The runtime's files that `prelude_library_lines` leaves out whole: the
# scheduler and kernel thread, the float text, the chaos scheduler, and the
# collector's partitioned heap and its verifier (`-Dheap_partitions`,
# `-Dheap_verify`), which are the collector as much as the memory layer in
# `prelude.iyi` is.
RUNTIME_FILES = {
    "concurrency.iyi", "thread.iyi", "float.iyi", "chaos.iyi", "chaos_points.iyi",
    "heap_partition.iyi", "heap_verify.iyi",
}


def prelude_library_lines() -> int:
    """The figure SPEC.md holds to `CEILING` lines: the library
    without any platform's floor.

    Everything under `src/iyi/` except two things. First, what Crystal's
    0.1.0 core got from outside its own count - the allocator and collector
    (Boehm's libgc; the block between two marks in prelude.iyi, and the
    partitioned heap's `heap_partition.iyi` and `heap_verify.iyi`), the
    scheduler and kernel thread (pthreads and libevent, beyond the 183 lines
    the ceiling already carries for fibers), and the float printer and parser
    (libc's printf and strtod). The chaos scheduler, which drives that
    scheduler from a seed under `-Diyi_chaos` (`chaos.iyi`, and its points
    in `Atomic`'s verbs, `chaos_points.iyi`; SPEC.md III.4.17), is the
    scheduler's too, and only `iyi test --chaos` builds it. Second, every
    platform's floor (`platform_floor_lines`), which is the rule SPEC.md I.4
    settled after Windows: 0.1.0's own floor was libc and was not in its
    3,734 either, so counting iyi's kernel32, syscall and libSystem arms
    compared a library that carries its floor against one that did not.

    `library_with_floor` is the same walk without that second exclusion, and
    is stated beside this everywhere this is, because a reader opening
    `src/iyi/` sees those lines too.
    """
    return library_with_floor_lines() - platform_floor_lines()


def library_with_floor_lines() -> int:
    """The library with every platform's floor still in it: the number a
    reader counts by opening the files. See `prelude_library_lines`."""
    files = sorted((REPO / "src/iyi").glob("*.iyi"))
    total = 0
    for path in files:
        lines = path.read_text().splitlines()
        if path.name in RUNTIME_FILES:
            continue
        if path.name == "prelude.iyi":
            start = next(i for i, l in enumerate(lines) if l.startswith("# ── The memory layer"))
            end = next(i for i, l in enumerate(lines) if l.startswith("# ── end of the memory layer"))
            total += len(lines) - (end - start + 1)
        else:
            total += len(lines)
    return total


# The OS, architecture and ABI flags. A build-configuration flag
# (`gc_boehm`, `release`, `preview_mt`) is not one: its arm is a choice
# about this build, not a platform's floor, and it stays in the count.
PLATFORM_FLAGS = frozenset("""
    linux darwin win32 wasm32 wasi unix bsd openbsd freebsd netbsd dragonfly
    solaris android musl gnu msvc x86_64 aarch64 arm armhf i386 avr bits32 bits64
""".split())

MACRO_DIRECTIVE = re.compile(r"\{%-?\s*(if|unless|elsif|else|end)\b(.*?)-?%\}")
MACRO_FLAG = re.compile(r"flag\?\(\s*:(\w+)")


def platform_floor_lines(only: str | None = None) -> int:
    """Lines of the library that exist only for a platform: inside a macro
    conditional whose condition names an OS, architecture or ABI flag.

    Every arm of such a conditional counts, `else` included: an `else` under
    `flag?(:linux)` is the code the other platforms take, and it exists for
    the same reason. Measured over exactly what `prelude_library_lines`
    counts, so the two subtract.

    SPEC.md I.4 held the library to 3,734 lines and records that Windows
    breached it. This is the number that says what closing the breach by
    rule rather than by rewrite would cost, and it is measured rather than
    counted by hand: the two figures the breach was first written with
    disagreed, one of them having subtracted Windows' arms alone from a
    sentence about every platform's.

    *only* narrows it to the arms naming one flag, for the breakdown.
    """
    files = sorted((REPO / "src/iyi").glob("*.iyi"))
    total = 0
    for path in files:
        if path.name in RUNTIME_FILES:
            continue
        lines = path.read_text().splitlines()
        if path.name == "prelude.iyi":
            start = next(i for i, l in enumerate(lines) if l.startswith("# ── The memory layer"))
            end = next(i for i, l in enumerate(lines) if l.startswith("# ── end of the memory layer"))
            lines = lines[:start] + lines[end + 1:]
        stack: list[bool] = []
        for line in lines:
            inside_before = any(stack)
            for kind, rest in MACRO_DIRECTIVE.findall(line):
                named = set(MACRO_FLAG.findall(rest))
                if only is None:
                    platform = bool(named) and named <= PLATFORM_FLAGS
                else:
                    platform = only in named
                if kind in ("if", "unless"):
                    stack.append(platform)
                elif kind in ("elsif", "else"):
                    if stack:
                        stack[-1] = stack[-1] or platform
                elif kind == "end":
                    if stack:
                        stack.pop()
            # The line carrying `{% if flag?(:win32) %}` is the arm's own.
            if inside_before or any(stack):
                total += 1
    return total


def samples_roundtrip() -> int:
    """The samples `bench/samples_roundtrip.sh` builds a second time from
    artifacts, with the source of every module they import deleted.

    The script's own list is the authority rather than a count typed beside it:
    the list names six and two files went on saying five.
    """
    text = (REPO / "bench/samples_roundtrip.sh").read_text()
    m = re.search(r'^SAMPLES="([^"]*)"', text, re.M)
    if not m:
        raise SystemExit(
            "doc_numbers: bench/samples_roundtrip.sh no longer names its samples "
            'in a `SAMPLES="..."` line, so this check cannot find them and is '
            "not checking anything"
        )
    return len(m.group(1).split())


# A module's mark (SPEC.md III.13): `@[Unsafe("why")]` at the start of a
# line. The positional reason is the module's alone - the compiler refuses
# it anywhere but first in its file - and a def's promise is spelled
# `@[Unsafe(call: ...)]`, which this does not match.
UNSAFE_MARK = re.compile(r'^@\[Unsafe\("', re.M)


def unsafe_marked(paths) -> int:
    """How many of the files carry III.13's module mark.

    SPEC.md III.13 says where the repository stands in marked files per
    directory, and those counts move whenever a module turns safe or starts
    handling raw memory, so they are measured here like the line counts.
    """
    return sum(1 for p in paths if UNSAFE_MARK.search(p.read_text()))


def iyimod_format() -> int:
    """The `.iyimod` format version the compiler writes.

    SPEC.md quotes it as a current fact about the artifact, and it said v19
    while the compiler wrote v51 — thirty-three bumps, none of which anyone
    thought to carry into the sentence. Read out of the constant, like every
    other number here.
    """
    text = (REPO / "src/compiler/iyi/iyimod.cr").read_text()
    m = re.search(r"^\s*FORMAT_VERSION = (\d+)_u32", text, re.M)
    if not m:
        raise SystemExit(
            "doc_numbers: src/compiler/iyi/iyimod.cr no longer states "
            "`FORMAT_VERSION = N_u32`, so this check cannot find it and is "
            "not checking anything"
        )
    return int(m.group(1))


# Each entry: the measured key, the pattern that quotes it as current, the file,
# and how many times that pattern is expected to appear there. The count is
# load-bearing: two sites in one file shared a pattern, and dropping one of them
# left the other matching, so the check went on passing while a sentence it was
# meant to cover had gone. A pattern must capture the number in group 1.
CLAIMS: list[tuple[str, str, str, int]] = [
    ("prelude", r"iyi's own library is ([\d,]+) lines", "README.md", 1),
    ("prelude", r"iyi's own library, ([\d,]+) lines", "README.md", 1),
    ("prelude", r"iyi's own prelude \| ([\d,]+) lines", "SPEC.md", 1),
    ("prelude_library", r"of which ([\d,]+) are the library held to the", "SPEC.md", 1),
    ("platform_floor", r"[Tt]he platform floor measures \*\*([\d,]+) lines\*\*", "SPEC.md", 1),
    ("platform_floor", r"floor of ([\d,]+) lines", "SPEC.md", 1),
    ("library_with_floor", r"([\d,]+) with every platform's floor", "SPEC.md", 1),
    ("library_with_floor", r"pening `src/iyi/` counts ([\d,]+)", "SPEC.md", 1),
    ("prelude_library", r"of which the library is ([\d,]+)", "SPEC.md", 1),
    ("prelude_library", r"the library:\n\*\*([\d,]+) lines\*\* of the", "SPEC.md", 1),
    ("prelude", r"still true of iyi's own ([\d,]+) lines", "SPEC.md", 1),
    ("prelude", r"Done: ([\d,]+) lines", "SPEC.md", 1),
    ("prelude", r"\| ([\d,]+)-line own prelude", "SPEC.md", 1),
    ("prelude", r"against iyi's own ([\d,]+)-line prelude", "SPEC.md", 1),
    ("prelude", r"against iyi's own ([\d,]+)-line library", "CHANGELOG.md", 1),
    ("prelude", r"against iyi's own ([\d,]+)-line", "samples/iyi/calc.iyi", 1),
    ("std", r"own prelude \+ ([\d,]+) in std", "SPEC.md", 1),
    ("compiler", r"\| ([\d,]+) lines, Crystal, forked", "SPEC.md", 1),
    # The other place the compiler's size is stated as current, and the reason
    # one file disagreed with itself by 25,747 lines: the row above covers the
    # comparison table, this one the release's own numbers table, and only the
    # first of them existed.
    ("compiler", r"\| hosted compiler \| ([\d,]+) lines of Crystal \|", "SPEC.md", 1),
    ("spec_iyi", r"\| ([\d,]+) for iyi \|", "SPEC.md", 1),
    # The artifact format, which drifted furthest of anything here: the
    # sentence said v19 while the compiler wrote v51.
    ("iyimod_format", r"`\.iyimod` v([\d,]+), checksum per section", "SPEC.md", 1),
    ("prelude_kb", r"library is ([\d,]+) KB on disk", "README.md", 1),
    ("prelude_kb", r"iyi's own ([\d,]+) KB prelude", "INSTALL.md", 1),
    ("std_kb", r"the ([\d,]+) KB of `src/std`", "INSTALL.md", 1),
    ("bang_names", r"standard library has \*\*([\d,]+) such names\*\*", "README.md", 1),
    ("generated", r"edit one module in a ([\d,]+)-line project", "README.md", 1),
    ("generated", r"reads all ([\d,]+) lines\s+again", "README.md", 1),
    # The same generated project, quoted seven more times in SPEC.md — the
    # numbers table at the top of it included — and every one of the seven said
    # 7,208 while the generator emitted 7,207. The two rows above name
    # README.md, so the correction landed there and nowhere else. The file that
    # states a number most often is the one that most needs a pattern.
    ("generated", r"rebuild \(30 modules, ([\d,]+) lines\)", "SPEC.md", 1),
    # Two sites, and the second wraps between "300" and "types", which is why
    # this matches whitespace rather than a space.
    ("generated", r"300\s+types, ([\d,]+) lines", "SPEC.md", 2),
    ("generated", r"30 modules and ([\d,]+) lines", "SPEC.md", 1),
    ("generated", r"it pays it on a ([\d,]+)-line project", "SPEC.md", 1),
    ("generated", r"one module edited in a ([\d,]+)-line project", "SPEC.md", 1),
    ("generated", r"30-module, ([\d,]+)-line project", "SPEC.md", 1),
    # The same project again as one row of the size sweep, which is where the
    # figure was right while the seven sentences above it were wrong.
    ("generated", r"30 modules of 10 types, ([\d,]+) lines", "SPEC.md", 1),
    # The count of sample programs was quoted as a word and drifted by three
    # before anything noticed, because the digit patterns above cannot see a
    # spelled-out number.
    # `[\w-]+` rather than `\w+`: past twenty the spelled-out number is
    # hyphenated, and `\w+` silently stopped matching the sentence at
    # "twenty-three" rather than reporting the count had moved.
    ("samples", r"\| ([\w-]+) programs:", "README.md", 1),
    # The same count in SPEC.md's numbers table, where it said 9 — the number
    # of samples there were when the row was written.
    ("samples", r"\| samples \| ([\d,]+) programs,", "SPEC.md", 1),
    # And the other half of that row, which is a count of the roundtrip's list
    # rather than of the directory, and had drifted the same way.
    ("samples_roundtrip", r"of which ([\d,]+) rebuild from artifacts", "SPEC.md", 1),
    # SPEC.md III.13's marks. A module turning safe, or starting to handle
    # raw memory, moves these, and the sentences say where the tree stands.
    ("unsafe_iyi", r"`src/iyi`'s ([\d,]+) marked files", "SPEC.md", 1),
    ("safe_iyi", r"each with its reason, and\s+([\d,]+) that need none", "SPEC.md", 1),
    ("unsafe_std", r"`src/std` has ([\d,]+) marked modules", "SPEC.md", 1),
    ("files_std", r"marked modules of\s+([\d,]+),", "SPEC.md", 1),
    ("unsafe_bench", r"bench has\s+([\d,]+) marked programs", "SPEC.md", 1),
    ("files_bench", r"marked programs of ([\d,]+),", "SPEC.md", 1),
    ("unsafe_samples", r"and (none) of `samples/iyi`'s", "SPEC.md", 1),
    ("samples", r"of `samples/iyi`'s ([\d,]+) programs", "SPEC.md", 1),
    # The blocks-and-declarations comparison, against the marks it names in
    # the same order: src/std, src/iyi, bench.
    ("unsafe_std", r"against ([\d,]+), [\d,]+ and\s+[\d,]+ module marks", "SPEC.md", 1),
    ("unsafe_iyi", r"against [\d,]+, ([\d,]+) and\s+[\d,]+ module marks", "SPEC.md", 1),
    ("unsafe_bench", r"against [\d,]+, [\d,]+ and\s+([\d,]+) module marks", "SPEC.md", 1),
]

# The prose spells small numbers as words and should keep doing so, so the
# check reads words as well as digits rather than pushing digits into a
# sentence to suit itself.
WORDS = {
    # "none" is how SPEC.md III.13 says samples carry no mark.
    "none": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
    "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
    "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16,
    "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20,
    "twenty-one": 21, "twenty-two": 22, "twenty-three": 23,
    "twenty-four": 24, "twenty-five": 25, "twenty-six": 26,
    "twenty-seven": 27, "twenty-eight": 28, "twenty-nine": 29, "thirty": 30,
}


def as_number(raw: str) -> int | None:
    bare = raw.replace(",", "")
    if bare.isdigit():
        return int(bare)
    return WORDS.get(bare.lower())


# The two version literals in CommandDriver copy the version files. An imported
# `.iyi` module may not read a file outside its own directory at compile time
# (upstream #189), so the copies are literals, and this is what keeps each one
# equal to its file. `chomp` is what the literal was made from: one trailing
# newline, as `read_file(...).chomp` removed.
DRIVER = "src/compiler/command/driver.iyi"
VERSION_PINS = (
    ("IYI_VERSION", "src/IYI_VERSION"),
    ("BASE_VERSION", "src/VERSION"),
)


def version_pins() -> list[str]:
    text = (REPO / DRIVER).read_text()
    problems: list[str] = []
    for const, rel in VERSION_PINS:
        value = (REPO / rel).read_text().removesuffix("\n")
        found = re.findall(rf'^\s*{const}\s*=\s*"([^"\n]*)"', text, re.M)
        if len(found) != 1:
            problems.append(
                f"{DRIVER}: {const} is written as a string literal {len(found)} time(s), "
                f"expected 1. The pin cannot find it, so it cannot check it"
            )
            continue
        if found[0] != value:
            problems.append(
                f"{DRIVER}: {const} is \"{found[0]}\", but {rel} says \"{value}\". "
                f"Set the literal to the file's contents, or change the file and the literal together"
            )
    return problems


# What `hello` weighs is held under a bound by bench/size_budget.py, which builds it in CI. README's sizes are held to those
# bounds: 36 KB stood there from August to December while the program grew to 443 KB, because nothing compared the two.
# A pattern has one group for each host of size_budget.py's BOUNDS, in the order they are named here.
SIZES = (
    (1, r"`hello` is \*\*([\d,]+) KB\*\* on Linux, ([\d,]+) KB on macOS and ([\d,]+) KB on Windows"),
    (2, r"\(([\d,]+), ([\d,]+) and ([\d,]+) KB with `--release`\)"),
)
SIZE_HOSTS = ("linux-x86_64", "darwin-arm64", "windows-x86_64")


def stated_sizes() -> list[str]:
    sys.path.insert(0, str(REPO / "bench"))
    from size_budget import BOUNDS

    readme = (REPO / "README.md").read_text(encoding="utf-8")
    problems: list[str] = []
    for index, pattern in SIZES:
        hits = re.findall(pattern, readme)
        if len(hits) != 1:
            problems.append(f"README.md: /{pattern}/ appears {len(hits)} time(s), expected 1, so nothing checks what hello weighs")
            continue
        for host, raw in zip(SIZE_HOSTS, hits[0]):
            bound = BOUNDS[host][index]
            # A bound is what was measured and a tenth more.
            if not bound * 0.8 <= int(raw.replace(",", "")) <= bound:
                problems.append(f"README.md: says {raw} KB for {host}, bench/size_budget.py's bound is {bound:,}: measure it again")
    return problems


def main() -> int:
    show_all = "--list" in sys.argv
    if missing := upstream_missing():
        print(
            f"doc_numbers: {missing} files of src/ that crystal-upstream.lock lists are not in this "
            f"tree, so what is measured here is not the library. Run: sh scripts/crystal-upstream.sh ensure",
            file=sys.stderr,
        )
        return 2
    truth = measured()
    # The site reads these rather than transcribing them, so the page and this
    # gate agree by construction: one measurement function, two consumers. A
    # number typed into a template is the artifact this project argues against.
    if "--json" in sys.argv:
        import json

        print(json.dumps(truth, indent=2, sort_keys=True))
        return 0
    wrong: list[str] = []
    found: list[str] = []

    for key, pattern, rel, expected in CLAIMS:
        fp = REPO / rel
        text = fp.read_text()
        hits = list(re.finditer(pattern, text))
        if len(hits) != expected:
            wrong.append(
                f"{rel}: /{pattern}/ appears {len(hits)} time(s), expected "
                f"{expected}. A sentence this was written to cover was reworded "
                f"or removed, so the check stopped checking it"
            )
            if not hits:
                continue
        for m in hits:
            line = text[: m.start()].count("\n") + 1
            stated = as_number(m.group(1))
            if stated is None:
                wrong.append(
                    f"{rel}:{line}  captured {m.group(1)!r}, which is neither a "
                    f"number nor a word this check knows. Add it to WORDS or "
                    f"tighten the pattern"
                )
                continue
            ok = stated == truth[key]
            found.append(f"{'ok  ' if ok else 'WRONG'}  {rel}:{line}  {key}={stated}")
            if not ok:
                wrong.append(
                    f"{rel}:{line}  says {key} is {stated:,}, tree measures {truth[key]:,}"
                )

    # The version literals in the command driver are copies of the version
    # files, not measurements of the tree, so they are checked against them.
    wrong.extend(version_pins())
    wrong.extend(stated_sizes())

    # The ceiling itself, which was prose and a habit until Windows walked
    # 508 lines over it and nothing failed. SPEC.md I.4 holds the library -
    # the figure above, every platform's floor excluded - to the lines that
    # core carried, and the rule is that a method entering
    # the library moves another out first. That is a number, so it is a
    # check: a library over the ceiling fails here, with what it is over by.
    if truth["prelude_library"] > CEILING:
        wrong.append(
            f"the library is {truth['prelude_library']:,} lines, {truth['prelude_library'] - CEILING:,} "
            f"over the {CEILING:,} ceiling (SPEC.md I.4). What enters the library moves something "
            f"out of it first, or moves to `src/std/`, which this figure does not count"
        )

    # And the ceiling SPEC.md names is that one. The count beside it may be the
    # same number, and an edit of the count once took the ceiling with it.
    spec = (REPO / "SPEC.md").read_text()
    named = list(re.finditer(r"are the library held to the ([\d,]+) ceiling", spec))
    if len(named) != 1:
        wrong.append(
            f"SPEC.md: the sentence that holds the library to its ceiling appears {len(named)} "
            f"time(s), expected 1, so nothing compares the ceiling it names"
        )
    for m in named:
        if as_number(m.group(1)) != CEILING:
            line = spec[: m.start()].count("\n") + 1
            wrong.append(
                f"SPEC.md:{line}  names a ceiling of {m.group(1)} lines, CEILING in this script is "
                f"{CEILING:,}. It is the owner's number: a new one is set in both"
            )

    if show_all:
        for f in found:
            print(f)
        print()

    print("measured:", ", ".join(f"{k}={v:,}" for k, v in sorted(truth.items())))

    if not wrong:
        print("the numbers the docs state are the numbers the tree has")
        return 0

    print("\nA NUMBER THE DOCS STATE AS CURRENT HAS DRIFTED\n")
    for w in wrong:
        print(f"  {w}")
    print(
        "\nUpdate the sentence, or update this script if what it measures is no "
        "longer what the sentence means. Counts are `wc -l`, which is the "
        "convention README states where it first quotes one."
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
