#!/usr/bin/env python3
"""Holds the self-hosted `tool format` to the hosted one (bench/selfhost_formatter_exercise.sh).

  tree ROOT HOSTED PORT WORK     every source of the checkout, formatted in place by both: a file no self-host change
                                 selects (scripts/ci_plan.py) is reported and does not fail
  mangle ROOT HOSTED PORT WORK   sources with their layout disturbed, formatted by both, twice
  cli HOSTED PORT WORK           the command line: paths, walks, excludes, stdin, line endings, messages, exit codes

HOSTED is a compiler (`tool format` is added), PORT the iyi-format program. Exits 1 when the two disagree, 2 when a
formatter cannot run.
"""
import importlib.util
import os
from pathlib import Path
import random
import re
import shutil
import subprocess
import sys

SKIPPED = {".git", ".build", ".iyi", ".direnv", ".junit", "coverage", "docs", "man", "tmp", "lib", "mods",
           "node_modules", "__pycache__"}


def run(command, cwd, data=None):
    env = dict(os.environ, NO_COLOR="1")
    result = subprocess.run(command, cwd=cwd, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            timeout=600, env=env)
    if result.returncode not in (0, 1):
        print(f"  FAILED: {command[0]} exited {result.returncode}: {result.stderr[-400:]!r}")
        sys.exit(2)
    return result


def lines(text):
    return sorted(text.decode("utf-8", "replace").splitlines())


def show(label, hosted, port, limit=12):
    """Prints the lines only one side has; answers whether there are any."""
    extra = [f"hosted: {line}" for line in hosted if line not in set(port)]
    extra += [f"port:   {line}" for line in port if line not in set(hosted)]
    for line in extra[:limit]:
        print(f"  {label}: {line[:240]}")
    return bool(extra)


def sources(root):
    """The iyi and Crystal sources of the checkout and the formatter's own fixtures, each under a name fmt reads."""
    for directory, dirs, names in os.walk(root):
        dirs[:] = sorted(name for name in dirs if name not in SKIPPED)
        for name in sorted(names):
            path = Path(directory) / name
            rel = path.relative_to(root).as_posix()
            if name.endswith((".iyi", ".cr")):
                yield rel, path.read_bytes()
            elif name.startswith("formatter_") and name.endswith(".fixture"):
                yield rel + ".iyi", path.read_bytes()


def format_both(files, hosted, port, work):
    """Formats a copy of *files* with each side. Answers the results and the two directories."""
    results = []
    for side, command in (("hosted", [hosted, "tool", "format"]), ("port", [port])):
        base = work / side
        shutil.rmtree(base, ignore_errors=True)
        for rel, data in files.items():
            target = base / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        results.append(run(command + ["."], base))
    return results


def differing(files, work):
    return [rel for rel in files if (work / "hosted" / rel).read_bytes() != (work / "port" / rel).read_bytes()]


def planner(root):
    spec = importlib.util.spec_from_file_location("formatter_ci_plan", root / "scripts/ci_plan.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def tree(root, hosted, port, work):
    failed = False
    for name, held in (("self-host", True), ("other", False)):
        selects = planner(root).is_selfhost
        files = {rel: data for rel, data in sources(root) if selects(rel.removesuffix(".fixture.iyi")) == held}
        failed = compare(name, files, hosted, port, work) and held or failed
    return failed


def compare(name, files, hosted, port, work):
    first, second = format_both(files, hosted, port, work)
    failed = show("NOT AS HOSTED", lines(first.stdout + first.stderr), lines(second.stdout + second.stderr))
    different = differing(files, work)
    for rel in different[:12]:
        print(f"  DIFFERS: {rel}")
    refused = sum(1 for line in lines(second.stderr) if "syntax error in" in line)
    changed = sum(1 for line in lines(second.stdout) if line.startswith("Format "))
    print(f"  {name}: {len(files) - len(different)} of {len(files)} files as hosted leaves them "
          f"({changed} rewritten, {refused} refused with hosted's sentence)")
    return failed or bool(different) or first.returncode != second.returncode


# Each disturbs the layout of a source, a list of lines, at a place *rnd* picks.
COMMENTS = ("# c", "#c", "#  two", "#=> 1", "##", "# ```\n# x=1\n# ```", "# \u65e5\u672c")
OPENERS = r"[(,\[{=|&+*]|\|\||&&|\bdo\b|\bthen\b|\belse\b|\bbegin\b"


def pick(rnd, text):
    if not text:
        text.append("")
    return rnd.choice([i for i, line in enumerate(text) if line.strip()] or [0])


def widen(rnd, text):
    i = pick(rnd, text)
    places = [k for k, char in enumerate(text[i]) if char == " "]
    if places:
        k = rnd.choice(places)
        text[i] = text[i][:k] + rnd.choice(("  ", " \t", "   ")) + text[i][k + 1:]


def indent(rnd, text):
    i = pick(rnd, text)
    for j in range(i, min(len(text), i + rnd.randint(1, 8))):
        text[j] = " " * rnd.randint(0, 7) + text[j].strip()


def trail(rnd, text):
    text[pick(rnd, text)] += rnd.choice(("  ", "\t", " ;", ";"))


def blank(rnd, text):
    i = rnd.randint(0, len(text))
    text[i:i] = [""] * rnd.randint(1, 3)


def unblank(rnd, text):
    empty = [i for i, line in enumerate(text) if not line.strip()]
    if empty:
        del text[rnd.choice(empty)]


def comment_after(rnd, text):
    text[pick(rnd, text)] += rnd.choice((" ", "   ")) + rnd.choice(COMMENTS)


def comment_line(rnd, text):
    i = rnd.randint(0, len(text))
    text[i:i] = (" " * rnd.randint(0, 6) + rnd.choice(COMMENTS)).split("\n")


def broken(rnd, text, places, inserted):
    i = pick(rnd, text)
    found = [match.end() for match in re.finditer(places, text[i])]
    if found:
        k = rnd.choice(found)
        text[i:i + 1] = (text[i][:k] + inserted + text[i][k:]).split("\n")


def break_after(rnd, text):
    broken(rnd, text, OPENERS, rnd.choice(("\n", "\n  ", "\n\n", "\n    ")))


def break_before(rnd, text):
    broken(rnd, text, r"(?=[)\]}|])", rnd.choice(("\n", "\n  ", ",\n")))


def break_comment(rnd, text):
    broken(rnd, text, OPENERS, " " + rnd.choice(COMMENTS) + "\n" + " " * rnd.randint(0, 6))


def backslash(rnd, text):
    broken(rnd, text, " ", rnd.choice(("\\\n", "\\\n   ")))


def join(rnd, text):
    i = pick(rnd, text)
    if i + 1 < len(text):
        text[i:i + 2] = [text[i] + "; " + text[i + 1].strip()]


MANGLERS = (widen, indent, trail, blank, unblank, comment_after, comment_line, break_after, break_before,
            break_comment, backslash, join)


def refusals(result):
    """The files a run refused."""
    return set(re.findall(r"'?\.[\\/](\d+)\.", result.stderr.decode("utf-8", "replace")))


def mangle(root, hosted, port, work):
    rnd = random.Random(20261224)
    originals = [(rel, data) for rel, data in sources(root) if len(data) < 60000]
    files = {}
    for number in range(2400):
        rel, data = originals[rnd.randrange(len(originals))]
        text = data.decode("utf-8", "replace").split("\n")
        for _ in range(rnd.choice((1, 1, 2, 3, 6))):
            MANGLERS[rnd.randrange(len(MANGLERS))](rnd, text)
        ending = "\r\n" if rnd.random() < 0.06 else "\n"
        files[f"{number:05}{Path(rel).suffix}"] = ending.join(text).encode("utf-8")
    first, second = format_both(files, hosted, port, work)
    kept_out = refusals(first)
    # What hosted refuses is the parser gate's subject: here the port formats, as hosted does, all that hosted formats.
    failed = False
    formatted = [rel for rel in files if rel[:5] not in kept_out]
    for rel in formatted:
        if rel[:5] in refusals(second) or (work / "hosted" / rel).read_bytes() != (work / "port" / rel).read_bytes():
            failed = True
            print(f"  DIFFERS: mangled {rel} (kept in {work})")
    again = [lines(run(command + ["."], work / side).stdout)
             for side, command in (("hosted", [hosted, "tool", "format"]), ("port", [port]))]
    failed = show("SECOND PASS", again[0], again[1]) or failed
    print(f"  mangled: {len(formatted)} of {len(files)} sources formatted as hosted formats them, "
          f"{len(again[1])} changed by a second pass as by hosted's")
    if len(formatted) < len(files) // 2:
        print("  FAILED: hosted refused more than half of the mangled sources")
        failed = True
    return failed


def cli_tree(base):
    shutil.rmtree(base, ignore_errors=True)
    for name in ("lib", "sub/.hid", "sub/deep", "sub/lib", "a [b]", "x{a,b}", "\u00fc", "empty"):
        (base / name).mkdir(parents=True)
    for name in ("x.iyi", "lib/l.iyi", "sub/s.iyi", "sub/b.iyi", "sub/deep/d.iyi", "sub/.hid/h.iyi", "sub/lib/v.iyi",
                 "a [b]/q.iyi", "x{a,b}/r.iyi", "\u00fc/\u00fc.iyi", "z.cr", "note.txt", "c,d.iyi", "sub/U.IYI"):
        (base / name).write_bytes(b"x=1\n")
    for name, data in (("ok.iyi", b"x = 1\n"), ("bad.iyi", b"x = (\n"), ("inv.iyi", b"x = 1\ny = \"a\xffb\"\n"),
                       ("crlf.iyi", b"x=1\r\ny=\"a\nb\"\r\nz=\"a\r\nb\"\r\nmacro m\r\n\"a\nb\"\r\nend\r\n"),
                       ("bom.iyi", b"\xef\xbb\xbfx=1\n"), ("empty.iyi", b""), ("nl.iyi", b"\n\n"), ("nonl.iyi", b"x=1")):
        (base / name).write_bytes(data)


CLI = (
    ([], None), (["--check"], None), (["--check", "."], None), (["--check", "lib"], None), (["sub/"], None),
    (["--check", "sub", "-e", "sub/deep"], None), (["--check", "-e", "sub"], None), (["--check", "-i", "lib"], None),
    (["x.iyi"], None), (["./x.iyi", "sub/../x.iyi"], None), (["ok.iyi"], None), (["--check", "ok.iyi"], None),
    (["bad.iyi", "x.iyi"], None), (["inv.iyi"], None), (["crlf.iyi"], None), (["bom.iyi"], None), (["empty.iyi"], None),
    (["nl.iyi"], None), (["nonl.iyi"], None), (["nope", "x.iyi"], None), (["a [b]"], None), (["x{a,b}"], None),
    (["\u00fc"], None), (["c,d.iyi"], None), (["empty"], None), (["sub/U.IYI"], None), (["-"], b"x=1"), (["-"], b""),
    (["-"], b"\n"), (["-"], b"x=("), (["--check", "-"], b"x=1\n"), (["--check", "-"], b"x = 1\n"),
    (["-"], b"x=1\r\ny=2\r\n"), (["-"], b"\xef\xbb\xbfx=1\n"), (["-"], b"\xff\xfe a"), (["-"], b"#!/usr/bin/env iyi\nx=1\n"),
    (["--stdin-filename", "a/b.iyi", "-"], b"x=("), (["--stdin-filename", "a.IYI", "-"], b"x=1"),
    (["--stdin-filename", "a.iyi", "x.iyi"], None), (["-", "x.iyi"], b"x=1"), ([""], None), (["x.iyi", ""], None),
    (["--bogus"], None), (["-e"], None), (["-h"], None), (["--no-color", "--check", "x.iyi"], None),
)


def cli(hosted, port, work):
    failed = False
    for args, data in CLI:
        seen = []
        for command in ([hosted, "tool", "format"], [port]):
            base = work / "cli"
            cli_tree(base)
            result = run(command + args, base, data)
            left = {path.relative_to(base).as_posix(): path.read_bytes() for path in base.rglob("*") if path.is_file()}
            seen.append((result.returncode, result.stdout, result.stderr, left))
        if seen[0] != seen[1]:
            failed = True
            print(f"  DIFFERS: tool format {args}: exit {seen[0][0]} and {seen[1][0]}")
            show("stdout", lines(seen[0][1]), lines(seen[1][1]))
            show("stderr", lines(seen[0][2]), lines(seen[1][2]))
            for name in seen[0][3]:
                if seen[0][3][name] != seen[1][3].get(name):
                    print(f"  left differently: {name}")
    print(f"  command line: {len(CLI)} calls, exit code, output, messages and files compared")
    return failed


def main():
    mode, args = sys.argv[1], [Path(arg) for arg in sys.argv[2:]]
    if mode == "cli":
        hosted, port, work = args
        return cli(str(hosted), str(port), work)
    root, hosted, port, work = args
    return {"tree": tree, "mangle": mangle}[mode](root, str(hosted), str(port), work)


sys.stdout.reconfigure(encoding="utf-8")
sys.exit(1 if main() else 0)
