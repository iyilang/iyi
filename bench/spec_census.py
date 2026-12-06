#!/usr/bin/env python3
"""Count iyi-authored spec examples still awaiting a move into iyi tests."""

import argparse
import collections
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_PIN = "14078a78261d4d62fa73ef17af331e15991f9f36"
LOCK = ROOT / "crystal-upstream.lock"
CEILING = ROOT / "bench" / "spec_census.ceiling"
LIBRARY = ("spec/std/", "spec/primitives/", "spec/manual/")
DEF = re.compile(r"^\s*(private\s+)?(def|macro)\s+([a-z_][A-Za-z0-9_?!]*)")
EX = re.compile(r"^\s*(it|pending)[ (]")


def git(*args, env=None, input=None):
    return subprocess.run(["git", "-C", str(ROOT), *args], check=True,
                          env=env, input=input, stdout=subprocess.PIPE).stdout


def lock_inputs():
    if not LOCK.exists():
        return DEFAULT_PIN, {}
    pin = None
    paths = {}
    for line in LOCK.read_text(encoding="utf-8").splitlines():
        if line.startswith("# commit "):
            match = re.fullmatch(r"# commit ([0-9a-f]{40})", line)
            if not match or pin is not None:
                raise ValueError(f"invalid commit in {LOCK.name}")
            pin = match.group(1)
        elif line.startswith("#") or not line:
            continue
        else:
            match = re.fullmatch(r"([0-7]{6}) blob ([0-9a-f]{40})\t(.+)", line)
            if not match:
                raise ValueError(f"invalid entry in {LOCK.name}: {line}")
            mode, oid, path = match.groups()
            if path in paths:
                raise ValueError(f"duplicate path in {LOCK.name}: {path}")
            paths[path] = (mode, oid)
    if pin is None:
        raise ValueError(f"missing commit in {LOCK.name}")
    return pin, paths


def pin_tree(pin):
    tree = {}
    for entry in git("ls-tree", "-r", "-z", pin, "--", "spec").split(b"\0"):
        if not entry:
            continue
        metadata, path = entry.split(b"\t", 1)
        mode, kind, oid = metadata.decode("ascii").split()
        if kind == "blob":
            tree[os.fsdecode(path)] = (mode, oid)
    return tree


def renamed_paths(pin, locked):
    with tempfile.TemporaryDirectory(prefix="spec-census-") as temp:
        env = os.environ.copy()
        env["GIT_INDEX_FILE"] = str(Path(temp) / "index")
        git("read-tree", "HEAD", env=env)
        index_entries = b"".join(
            f"{mode} {oid}\t".encode("ascii") + os.fsencode(path) + b"\0"
            for path, (mode, oid) in locked.items()
        )
        git("update-index", "-z", "--index-info", env=env, input=index_entries)
        entries = git("diff", "--cached", "-M50%", "--name-status", "--diff-filter=R",
                      "-z", pin, "--", "spec", env=env).split(b"\0")
    return {os.fsdecode(entries[i + 2]): os.fsdecode(entries[i + 1])
            for i in range(0, len(entries) - 1, 3)}


def blobs(oids):
    result = {}
    process = subprocess.Popen(["git", "-C", str(ROOT), "cat-file", "--batch"],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        for oid in sorted(oids):
            process.stdin.write((oid + "\n").encode("ascii"))
            process.stdin.flush()
            header = process.stdout.readline().decode("ascii").split()
            if len(header) != 3 or header[1] != "blob":
                raise ValueError(f"cannot read pinned blob {oid}")
            size = int(header[2])
            data = process.stdout.read(size)
            if len(data) != size or process.stdout.read(1) != b"\n":
                raise ValueError(f"incomplete pinned blob {oid}")
            result[oid] = data.decode("utf-8", "replace")
    finally:
        process.stdin.close()
        process.stdout.close()
        status = process.wait()
    if status:
        raise ValueError(f"git cat-file exited {status}")
    return result


def normalize(text):
    text = re.sub(r"<<([-~]?)(['\"]?)CRYSTAL\2", r"<<\1\2CODE\2", text)
    text = re.sub(r"(?m)^(\s*)CRYSTAL\b", r"\1CODE", text)
    for old, new in (("Crystal::", "Iyi::"), ("crystal_path", "iyi_path"),
                     ("CrystalPath", "IyiPath")):
        text = text.replace(old, new)
    return text


def helpers(text):
    found = {}
    lines = text.splitlines()
    for i, line in enumerate(lines):
        match = DEF.match(line)
        if match and any(EX.match(next_line) for next_line in lines[i + 1:i + 4]):
            found[match.group(3)] = bool(match.group(1))
    return found


def examples(text, private, public):
    names = {"it", "pending"} | public | private
    pattern = re.compile(r"^\s*(" + "|".join(sorted(map(re.escape, names), key=len, reverse=True))
                         + r")(\(|\s+[^=\s.])")
    return [line.strip() for line in text.splitlines() if pattern.match(line)]


def census(pin, locked, prove=False):
    upstream = pin_tree(pin)
    locked_specs = {path: entry for path, entry in locked.items()
                    if path.startswith("spec/") and path.endswith(".cr")}
    for path, entry in locked_specs.items():
        if upstream.get(path) != entry:
            raise ValueError(f"{LOCK.name} entry differs from pin: {path}")
    tracked = {os.fsdecode(path) for path in git("ls-files", "-z", "--", "spec").split(b"\0")
               if path.endswith(b".cr")}
    overlap = tracked & locked_specs.keys()
    if overlap:
        raise ValueError(f"tracked path also in {LOCK.name}: {sorted(overlap)[0]}")
    paths = sorted(tracked | locked_specs.keys())
    renames = renamed_paths(pin, locked)
    source = {path: upstream.get(renames.get(path, path)) for path in paths}
    pinned = blobs({entry[1] for entry in source.values() if entry} |
                   {entry[1] for entry in locked_specs.values()})
    texts = {path: (pinned[locked_specs[path][1]] if path in locked_specs else
                    (ROOT / path).read_text(encoding="utf-8", errors="replace"))
             for path in paths}
    if prove:
        target = next((path for path in paths if not path.startswith(LIBRARY)), None)
        if target is None:
            raise ValueError("no compiler-side spec for the control")
        marker = 'it "__spec_census_control__" do'
        while marker in texts[target]:
            marker = marker.replace('" do', '_" do')
        texts[target] += "\n" + marker + "\nend\n"
    public = {name for text in texts.values() for name, private in helpers(text).items() if not private}
    rows = []
    for path in paths:
        text = texts[path]
        entry = source[path]
        previous = pinned[entry[1]] if entry else None
        if path not in renames and previous == text:
            continue
        mine = examples(text, {name for name, private in helpers(text).items() if private}, public)
        if previous is None:
            kind = "iyi-only"
            added = len(mine)
        else:
            previous = normalize(previous)
            private = {name for name, is_private in helpers(previous).items() if is_private}
            theirs = collections.Counter(examples(previous, private, public))
            added = 0
            for line in mine:
                if theirs[line] > 0:
                    theirs[line] -= 1
                else:
                    added += 1
            kind = "renamed" if path in renames else "changed"
        if added:
            rows.append((path, kind, added))
    compiler = sum(count for path, _, count in rows if not path.startswith(LIBRARY))
    library = sum(count for path, _, count in rows if path.startswith(LIBRARY))
    tests = ROOT / "test"
    named = sum(line.lstrip().startswith('test "')
                for path in tests.rglob("*_test.iyi") if path.is_file()
                for line in path.read_text(encoding="utf-8", errors="replace").splitlines())
    return rows, compiler, library, named


def judgment(compiler, ceiling):
    if compiler > ceiling:
        return (f"FAIL: compiler-side examples {compiler} exceed the ceiling {ceiling}. "
                "A new example went into spec/ and belongs in an iyi test under test/.")
    if compiler < ceiling:
        return (f"LOWER THE CEILING: compiler-side examples fell from {ceiling} to {compiler}.\n"
                f"Write this line into bench/spec_census.ceiling:\n{compiler}")
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    choice = parser.add_mutually_exclusive_group()
    choice.add_argument("--prove", action="store_true", help="add one example in memory and check it is caught")
    choice.add_argument("--pin", action="store_true", help="print the pin needed for the census")
    args = parser.parse_args()
    try:
        pin, locked = lock_inputs()
        if args.pin:
            print(pin)
            return 0
        ceiling = int(CEILING.read_text(encoding="utf-8").strip())
        rows, compiler, library, named = census(pin, locked, args.prove)
        verdict = judgment(compiler, ceiling)
        if args.prove:
            if verdict and compiler > ceiling:
                print("caught: " + verdict)
                return 0
            print("NOT CAUGHT: the added compiler-side example did not exceed the ceiling")
            if verdict:
                print(verdict)
            return 1
        for path, kind, count in rows:
            print(f"{path}\t{kind}\t{count}")
        totals = (f"Compiler-side examples: {compiler}\n"
                  f"Library examples: {library}\n"
                  f"Named iyi test cases: {named}\n")
        print(totals, end="")
        if os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
                summary.write(totals)
        if verdict:
            print(verdict)
            return 1
        return 0
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"spec_census: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
