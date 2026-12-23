#!/usr/bin/env python3
"""Holds `iyi guide`'s pages (src/compiler/command/guide) to what they claim.

    python3 bench/guide.py              # every check
    python3 bench/guide.py --self-test  # the gate catches what it must

Fences, per page:

  * ```iyi and ```iyi compile: snippets, checked as std's doc examples are
    (bench/std_docs.py): each is a module of its own, and `expr # => value`
    must have `expr.inspect == value`.
  * ```iyi file=PATH: a file the page's later programs read.
  * ```iyi program: a whole program, run; a ```text block after it is its
    exact output.
  * ```iyi test: a test file, run with `iyi test`, which must pass.
  * ```iyi error: a program that must not compile; each line of the ```text
    block after it is in the message.

And: `iyi guide TOPIC` prints each page byte for byte (and so does the
self-hosted compiler, when $IYI_SELFHOST names one); every verb and topic a
page names exists; std.md names every std module and no missing one; the
skill file stays small enough to be read whole.
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass

import std_docs

REPO = std_docs.REPO
SRC = std_docs.SRC
PAGES = SRC / "compiler" / "command" / "guide"
SKILL_LIMIT = 6 * 1024

OPEN = re.compile(r"^```([a-z]*)(?:\s+(\S+))?\s*$")
CLOSE = re.compile(r"^```\s*$")
MODULE = re.compile(r"^module\s+(\S+)", re.M)
# A command as a page writes one: in `code`, or a line of a ```sh block.
CODE = re.compile(r"(?<!`)`(?!`)([^`\n]+)`")
VERB = re.compile(r"^\s*(?:\$\s+)?(?:.*&& )?iyi ([a-z_]+)(?: ([a-z-]+))?")


@dataclass
class Fence:
    line: int  # the first code line's number in the page
    lang: str
    flag: str
    lines: list[str]

    @property
    def text(self) -> str:
        return "".join(line + "\n" for line in self.lines)


def fences(page: pathlib.Path, problems: list[str]) -> list[Fence]:
    out: list[Fence] = []
    current: Fence | None = None
    for number, line in enumerate(page.read_text().splitlines(), 1):
        if current is None:
            opening = OPEN.match(line)
            if opening:
                current = Fence(number + 1, opening.group(1), opening.group(2) or "", [])
        elif CLOSE.match(line):
            out.append(current)
            current = None
        else:
            current.lines.append(line)
    if current is not None:
        problems.append(f"{page.name}:{current.line - 1}: a ``` fence is not closed")
    return out


def snippet_blocks(source: pathlib.Path, report: std_docs.Report) -> list[std_docs.Block]:
    blocks = []
    for fence in fences(source, report.problems):
        if fence.lang == "iyi" and fence.flag in ("", "compile"):
            lines = [(fence.line + i, 1, text) for i, text in enumerate(fence.lines)]
            blocks.append(std_docs.Block(fence.line, "compile" if fence.flag == "compile" else "run", lines))
    return blocks


def source_path(work: pathlib.Path, fence: Fence, where: str, problems: list[str]) -> pathlib.Path | None:
    named = MODULE.search(fence.text)
    if not named:
        problems.append(f"{where}: a ```iyi {fence.flag} block needs a `module` line")
        return None
    path = work / f"{named.group(1)}.iyi"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(fence.text)
    return path


def check_programs(page: pathlib.Path, work: pathlib.Path, problems: list[str]) -> int:
    all_fences = fences(page, [])
    checked = 0
    for index, fence in enumerate(all_fences):
        if fence.lang != "iyi" or fence.flag in ("", "compile"):
            continue
        where = f"{page.name}:{fence.line}"
        checked += 1
        following = all_fences[index + 1] if index + 1 < len(all_fences) else None
        expected = following if following and following.lang == "text" else None
        if fence.flag.startswith("file="):
            path = work / fence.flag[len("file="):]
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(fence.text)
            continue
        if fence.flag not in ("program", "test", "error"):
            problems.append(f"{where}: unknown fence flag `{fence.flag}`")
            continue
        path = source_path(work, fence, where, problems)
        if path is None:
            continue
        verb = {"program": "run", "test": "test", "error": "check"}[fence.flag]
        proc = std_docs.run_iyi([verb, str(path.relative_to(work))], [work, SRC], work)
        output = proc.stdout + proc.stderr
        if fence.flag == "error":
            if expected is None:
                problems.append(f"{where}: an ```iyi error block needs a ```text block naming the message")
            elif proc.returncode == 0:
                problems.append(f"{where}: compiled, but the page says it does not")
            else:
                for line in expected.lines:
                    if line.strip() and line.strip() not in output:
                        problems.append(f"{where}: the error does not say `{line.strip()}`:\n{output.strip()[-800:]}")
        elif proc.returncode != 0:
            problems.append(f"{where}: `iyi {verb}` failed:\n{output.strip()[-1500:]}")
        elif fence.flag == "program" and expected is not None and proc.stdout != expected.text:
            problems.append(f"{where}: printed {proc.stdout!r}, the page says {expected.text!r}")
    return checked


def check_examples(pages: list[pathlib.Path], problems: list[str]) -> int:
    std_docs.blocks_of = snippet_blocks
    total = 0
    with tempfile.TemporaryDirectory(prefix="iyi-guide-") as temp:
        for page in pages:
            work = pathlib.Path(temp) / page.stem.replace("-", "_")
            work.mkdir()
            report = std_docs.Report(page.stem)
            std_docs.check_examples(page.stem.replace("-", "_"), page, [SRC], report, work)
            problems.extend(report.problems)
            total += report.examples + check_programs(page, work, problems)
    return total


def verbs() -> set[str]:
    proc = subprocess.run([std_docs.compiler(), "help"], capture_output=True, text=True, timeout=60)
    listed = set(re.findall(r"^    ([a-z_]+)(?:\s|,)", proc.stdout, re.M))
    return listed | {"fmt", "format"}


def check_references(pages: list[pathlib.Path], problems: list[str]) -> None:
    topics = {page.stem for page in pages}
    known = verbs()
    modules = {path.stem for path in (SRC / "std").glob("*.iyi")}
    for page in pages:
        text = page.read_text()
        commands = CODE.findall(text)
        for fence in fences(page, []):
            if fence.lang == "sh":
                commands.extend(fence.lines)
        for command in commands:
            named = VERB.match(command)
            if not named:
                continue
            verb, topic = named.groups()
            if verb not in known:
                problems.append(f"{page.name}: `iyi {verb}` is not a command")
            elif verb == "guide" and topic and topic not in topics:
                problems.append(f"{page.name}: `iyi guide {topic}` is not a topic")
        for name in sorted(set(re.findall(r"\bstd/([a-z0-9_]+)\b", text))):
            if name != "NAME" and name not in modules:
                problems.append(f"{page.name}: std/{name} is not a module")
    index = next((page for page in pages if page.stem == "std"), None)
    if index is not None:
        named = set(re.findall(r"`std/([a-z0-9_]+)`", index.read_text()))
        for name in sorted(modules - named):
            problems.append(f"{index.name}: std/{name} is not listed")
    skill = next((page for page in pages if page.stem == "skill"), None)
    if skill is not None and len(skill.read_bytes()) > SKILL_LIMIT:
        problems.append(f"{skill.name}: {len(skill.read_bytes())} bytes, over the {SKILL_LIMIT} a skill file may be")


def check_binary(binary: str, pages: list[pathlib.Path], problems: list[str]) -> None:
    def guide(*args: str) -> subprocess.CompletedProcess:
        with tempfile.TemporaryDirectory(prefix="iyi-guide-cwd-") as empty:
            return subprocess.run([binary, "guide", *args], capture_output=True, cwd=empty, timeout=60)

    listing = guide()
    if listing.returncode != 0:
        problems.append(f"{binary}: `iyi guide` failed: {listing.stderr.decode(errors='replace')}")
        return
    listed = set(re.findall(r"^  ([a-z-]+)\s", listing.stdout.decode(), re.M))
    wanted = {page.stem for page in pages}
    if listed != wanted:
        problems.append(f"{binary}: `iyi guide` lists {sorted(listed)}, the pages are {sorted(wanted)}")
    for page in pages:
        proc = guide(page.stem)
        if proc.returncode != 0 or proc.stdout != page.read_bytes():
            problems.append(f"{binary}: `iyi guide {page.stem}` does not print {page.name}")
    missing = guide("modulez")
    if missing.returncode != 1 or b"modules" not in missing.stderr:
        problems.append(f"{binary}: `iyi guide modulez` should exit 1 naming `modules`, exit "
                        f"{missing.returncode}: {missing.stderr.decode(errors='replace')}")


def run(directory: pathlib.Path, binaries: list[str]) -> tuple[list[str], int]:
    pages = sorted(directory.glob("*.md"))
    problems: list[str] = []
    if not pages:
        return [f"no pages in {directory}"], 0
    check_references(pages, problems)
    examples = check_examples(pages, problems)
    for binary in binaries:
        check_binary(binary, pages, problems)
    return problems, examples


# Each plants one defect in a copy of the pages; the gate must report it.
MUTANTS = [
    ("a wrong `# =>` value", "syntax.md", "area(3, 4)                 # => 12", "area(3, 4)                 # => 13"),
    ("a wrong program output", "modules.md", "DONE\n", "done\n"),
    ("a failing test file", "tests.md", "assert_eq(s.pop, 2)", "assert_eq(s.pop, 3)"),
    ("an error that does not happen", "unsafe.md", "x = 1\np = pointerof(x)\nputs p.value", "puts 1"),
    ("a module missing from std.md", "std.md", "`std/zip`, ", ""),
    ("an unknown topic", "start.md", "iyi guide syntax", "iyi guide sintax"),
]


def self_test() -> int:
    failed = 0
    for name, page, old, new in MUTANTS:
        with tempfile.TemporaryDirectory(prefix="iyi-guide-mutant-") as temp:
            directory = pathlib.Path(temp) / "guide"
            shutil.copytree(PAGES, directory)
            text = (directory / page).read_text()
            if old not in text:
                print(f"  self-test: {name}: {page} no longer holds the text it changes")
                failed += 1
                continue
            (directory / page).write_text(text.replace(old, new, 1))
            problems, _ = run(directory, [])
            caught = [problem for problem in problems if page.removesuffix(".md") in problem.replace("-", "_")]
            if not caught:
                print(f"  self-test: {name} was not caught; problems: {problems}")
                failed += 1
    print(f"self-test: {len(MUTANTS) - failed} of {len(MUTANTS)} defects caught")
    return 1 if failed else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--self-test", action="store_true", help="prove each kind of defect is caught")
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    binaries = [std_docs.compiler()]
    if os.environ.get("IYI_SELFHOST"):
        binaries.append(os.environ["IYI_SELFHOST"])
    problems, examples = run(PAGES, binaries)
    for problem in problems:
        print(problem)
    print(f"guide: {examples} examples, {len(problems)} problems")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
