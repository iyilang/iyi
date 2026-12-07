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


def census(pin, locked, control=None, drop=None):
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
    paths = sorted(tracked | locked_specs.keys(), key=os.fsencode)
    renames = renamed_paths(pin, locked)
    source = {path: upstream.get(renames.get(path, path)) for path in paths}
    pinned = blobs({entry[1] for entry in source.values() if entry} |
                   {entry[1] for entry in locked_specs.values()})
    texts = {path: (pinned[locked_specs[path][1]] if path in locked_specs else
                    (ROOT / path).read_text(encoding="utf-8", errors="replace"))
             for path in paths}
    if control is not None:
        marker = 'it "__spec_census_control__" do'
        while marker in texts[control]:
            marker = marker.replace('" do', '_" do')
        texts[control] += "\n" + marker + "\nend\n"
    if drop is not None:
        lines = texts[drop].splitlines(keepends=True)
        first = next(i for i, line in enumerate(lines) if EX.match(line))
        texts[drop] = "".join(lines[:first] + lines[first + 1:])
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


def read_ceiling(allow_conflicts=False):
    text = CEILING.read_text(encoding="utf-8")
    header = []
    rows = {}
    in_conflict = False
    had_conflict = False
    for line in text.splitlines():
        if line.startswith("<<<<<<< ") and allow_conflicts and not in_conflict:
            in_conflict = True
            had_conflict = True
            continue
        if in_conflict:
            if line.startswith(">>>>>>> "):
                in_conflict = False
            continue
        if line.startswith("#") and not rows:
            header.append(line)
            continue
        fields = line.split("\t")
        if (len(fields) != 2 or not fields[0].startswith("spec/") or
                not fields[0].endswith(".cr") or fields[0].startswith(LIBRARY) or
                not re.fullmatch(r"[1-9][0-9]*", fields[1])):
            raise ValueError(f"invalid ceiling row: {line}")
        path, count = fields
        if path in rows:
            raise ValueError(f"duplicate ceiling row: {path}")
        rows[path] = int(count)
    if in_conflict:
        raise ValueError("unfinished conflict in the ceiling")
    if not header:
        raise ValueError("the ceiling needs a comment header")
    return header, rows, text, had_conflict


def compiler_rows(rows):
    return {path: count for path, _, count in rows if not path.startswith(LIBRARY)}


def judgment(measured, ceiling):
    differences = []
    for path in sorted(measured.keys() | ceiling.keys(), key=os.fsencode):
        if path not in ceiling:
            differences.append(f"NO CEILING: {path}: {measured[path]}")
        elif path not in measured:
            differences.append(f"STALE ROW: {path}")
        elif measured[path] > ceiling[path]:
            differences.append(f"ABOVE CEILING: {path}: {ceiling[path]} -> {measured[path]}")
        elif measured[path] < ceiling[path]:
            differences.append(f"LOWER THE CEILING: {path}: {ceiling[path]} -> {measured[path]}")
    return differences


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    choice = parser.add_mutually_exclusive_group()
    choice.add_argument("--prove", action="store_true", help="add one example in memory and check it is caught")
    choice.add_argument("--pin", action="store_true", help="print the pin needed for the census")
    args = parser.parse_args()
    write = os.environ.get("SPEC_CENSUS_WRITE") == "1"
    if args.prove and write:
        print("spec_census: --prove cannot be combined with SPEC_CENSUS_WRITE=1", file=sys.stderr)
        return 1
    try:
        pin, locked = lock_inputs()
        if args.pin:
            print(pin)
            return 0
        header, ceiling, original, had_conflict = read_ceiling(allow_conflicts=write)
        rows, compiler, library, named = census(pin, locked)
        measured = compiler_rows(rows)
        if args.prove:
            target = next((path for path in measured if path in ceiling), None)
            if target is None:
                print("NOT CAUGHT: no compiler-side example has a ceiling row")
                return 1
            control_rows, _, _, _ = census(pin, locked, control=target)
            differences = judgment(compiler_rows(control_rows), ceiling)
            expected = f"ABOVE CEILING: {target}: {ceiling[target]} -> {ceiling[target] + 1}"
            if differences != [expected]:
                print("NOT CAUGHT: the control did not produce exactly its ABOVE CEILING line")
                for line in differences:
                    print(line)
                return 1
            print("caught: " + expected)
            # A removed example has to be reported too, or a ceiling never
            # comes down: drop one example from a file iyi wrote whole that
            # holds more than one, so its row stays and has to fall.
            target = next((path for path, kind, _ in rows
                           if kind == "iyi-only" and ceiling.get(path, 0) > 1), None)
            if target is None:
                print("NOT CAUGHT: no iyi-only compiler-side file has a ceiling above 1")
                return 1
            control_rows, _, _, _ = census(pin, locked, drop=target)
            differences = judgment(compiler_rows(control_rows), ceiling)
            expected = f"LOWER THE CEILING: {target}: {ceiling[target]} -> {ceiling[target] - 1}"
            if differences != [expected]:
                print("NOT CAUGHT: the dropped example did not produce exactly its line")
                for line in differences:
                    print(line)
                return 1
            print("caught: " + expected)
            return 0
        for path, kind, count in rows:
            print(f"{path}\t{kind}\t{count}")
        totals = (f"Compiler-side examples: {compiler}\n"
                  f"Library examples: {library}\n"
                  f"Named iyi test cases: {named}\n")
        print(totals, end="")
        if os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
                summary.write(totals)
        differences = judgment(measured, ceiling)
        if differences:
            for line in differences:
                print(line)
            print("Tests of how an iyi program behaves belong in a *_test.iyi file run by iyi test, not in spec/.")
            print("Unit specs of the compiler written in Crystal, or of Crystal mode, stay in spec/.")
            print("After review, run SPEC_CENSUS_WRITE=1 python3 bench/spec_census.py and commit the rewritten rows.")
        if write:
            updated = "\n".join(header + [f"{path}\t{measured[path]}"
                                for path in sorted(measured, key=os.fsencode)]) + "\n"
            if updated != original:
                CEILING.write_text(updated, encoding="utf-8")
                if had_conflict:
                    print("Removed conflict markers from bench/spec_census.ceiling.")
                print("Wrote bench/spec_census.ceiling.")
            else:
                print("Ceiling unchanged.")
            return 0
        return 1 if differences else 0
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"spec_census: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
