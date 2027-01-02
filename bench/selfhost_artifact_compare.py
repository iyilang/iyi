#!/usr/bin/env python3
"""Compares two directories of .iyimod files, the hosted compiler's and the port's, section by section and whole.

  selfhost_artifact_compare.py HOSTED PORT [-v] [--limit N] [--only MODULE] [--section NAME] [--temporaries] [--mended]

Prints a line for each module that differs, with the sections that do, then how many are byte-equal; -v shows where.

--temporaries forgives one thing: the number of a `__temp_N` the compiler made in a body that travels. It counts every such
name of the program so far, and the two compilers read a program's files in another order. The rest of the body, the places
of its nodes and every hash that is not over such a body still have to agree; the last line says how many modules it forgave.

--mended forgives what the port writes right and hosted wrong, in a module whose bodies differ in nothing else: a def that yields
without naming its block has `&` in its header (read back without it, it took no block), and the copy of `to_s` a class object was
given is left out (`puts typeof(shape)`: read back it was the objects' own `to_s`).
"""
import argparse
import os
import re
import struct
import sys

NAMES = {1: "Header", 2: "Hashes", 3: "Imports", 4: "Exports", 5: "MacroBodies", 6: "MonoBodies", 7: "ObjectCode",
         8: "Initialiser", 9: "TypeIds", 10: "Constants", 11: "Requires", 12: "Regexes", 13: "ClassVars", 14: "MatchTypes",
         15: "Symbols", 16: "TopLevel", 17: "Reopened", 18: "Libs", 19: "TopLevelFuns", 20: "Inputs", 21: "SymbolLiterals",
         64: "Layouts", 65: "SourcePositions", 66: "Spawns", 67: "Reaches", 68: "Demands", 69: "Doc", 128: "Bodies"}
TEMPORARY = re.compile(rb"__temp_\d+")
CLASS_COPY = re.compile(rb"[^#]+#to_s\([^)]*\)")


class Reader:
    def __init__(self, data):
        self.data, self.at = data, 0

    def number(self):
        self.at += 4
        return struct.unpack_from("<I", self.data, self.at - 4)[0]

    def text(self):
        size = self.number()
        self.at += size
        return self.data[self.at - size:self.at]


def sections(path):
    with open(path, "rb") as file:
        data = file.read()
    count = struct.unpack_from("<I", data, 12)[0]
    at, body, found = 16, 16 + 16 * count, {}
    for _ in range(count):
        kind, _, length, _ = struct.unpack_from("<HHIQ", data, at)
        found[NAMES.get(kind, str(kind))] = data[body:body + length]
        at += 16
        body += length
    return data, found


def bodies(payload):
    if not payload:
        return {}
    read = Reader(payload)
    return {read.text(): read.text() for _ in range(read.number())}


# The hosted artifacts are recorded ones: they name the files by the directories of the machine that
# recorded them. A path is read from the gate's scratch directory, or the repository's own trees, on.
ROOT = re.compile(rb"^.*(/tmp\.\w+/|/(?=(src/iyi|src/std|samples|bench)/))")


def relative(path):
    return ROOT.sub(b"", path)


def header(payload):
    read = Reader(payload)
    return [relative(read.text()) for _ in range(4)], payload[read.at:]


def places(payload):
    """Where each node of each travelling text was written: {body: [(offset, file, line, column)]}."""
    if not payload:
        return {}
    read = Reader(payload)
    files = [relative(read.text()) for _ in range(read.number())]

    def entries():
        return [(read.number(), files[read.number()], read.number(), read.number()) for _ in range(read.number())]

    found = {}
    for _ in range(read.number()):
        key = read.text()
        found[key] = entries()
    found[b"(initialiser)"] = entries()
    return found


def edges(payload):
    read, found = Reader(payload), []
    for _ in range(read.number()):
        found.append([read.text(), read.text(), read.text(), read.data[read.at]])
        read.at += 1
    return found, payload[read.at:]


def renumbered(found):
    """The module with each temporary's number left out, and the places of the nodes after it moved back."""
    texts, moved = bodies(found.get("MonoBodies")), places(found.get("SourcePositions"))
    blank = {key: TEMPORARY.sub(b"__temp_", text) for key, text in texts.items()}
    for key, text in texts.items():
        ends = [(one.end(), one.end() - one.start() - len(b"__temp_")) for one in TEMPORARY.finditer(text)]
        moved[key] = [(at - sum(size for end, size in ends if end <= at), *rest) for at, *rest in moved.get(key, [])]
    return blank, moved


def mended(one, other):
    """Whether the two modules' bodies are the same but for the two things --mended forgives."""
    forgiven = False
    for mine, theirs in zip(renumbered(one), renumbered(other)):
        for key in [key for key in theirs if key not in mine and key.endswith(b"&") and key[:-1] in mine]:
            theirs[key[:-1]] = theirs.pop(key)
            forgiven = True
        for key in [key for key in mine if key not in theirs and CLASS_COPY.fullmatch(key)]:
            del mine[key]
            forgiven = True
        if mine != theirs:
            return False
    return forgiven


def tokens(payload):
    """The payload as length-prefixed strings where it reads as them, else as numbers and bytes."""
    at, found = 0, []
    while at < len(payload):
        if at + 4 > len(payload):
            found.append(payload[at])
            at += 1
            continue
        size = struct.unpack_from("<I", payload, at)[0]
        text = payload[at + 4:at + 4 + size]
        if 0 < size <= len(payload) - at - 4 and all(b >= 32 or b in (9, 10, 13) for b in text):
            found.append(text.decode("utf-8", "replace"))
            at += 4 + size
        else:
            found.append(size)
            at += 4
    return found


def first_difference(one, other):
    return next((i for i, (a, b) in enumerate(zip(one, other)) if a != b), min(len(one), len(other)))


def show(section, one, other, limit):
    if section in ("MonoBodies", "SourcePositions"):
        read = bodies if section == "MonoBodies" else places
        one, other = read(one), read(other)
        keys = [key for key in sorted(set(one) | set(other)) if one.get(key) != other.get(key)]
        for key in keys[:limit]:
            if key not in one or key not in other:
                print(f"      only {'hosted' if key in one else 'port'}: {key.decode()!r}")
                continue
            print(f"      {key.decode()!r}")
            if section == "MonoBodies":
                at = first_difference(one[key], other[key])
                print(f"        H ...{one[key][max(0, at - 60):at + 100]!r}\n        P ...{other[key][max(0, at - 60):at + 100]!r}")
            else:
                mine, theirs = set(one[key]), set(other[key])
                print(f"        H {sorted(mine - theirs)[:4]}\n        P {sorted(theirs - mine)[:4]}")
        print(f"      {len(keys)} of {len(set(one) | set(other))}")
        return
    if section not in ("Initialiser", "Doc"):
        one, other = tokens(one), tokens(other)
    at, near = first_difference(one, other), 60 if isinstance(one, bytes) else 4
    print(f"      H {one[max(0, at - near):at + near]}\n      P {other[max(0, at - near):at + near]}")


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("hosted")
    parser.add_argument("port")
    parser.add_argument("-v", action="store_true")
    parser.add_argument("--limit", type=int, default=3)
    parser.add_argument("--only")
    parser.add_argument("--section")
    parser.add_argument("--temporaries", action="store_true")
    parser.add_argument("--mended", action="store_true")
    options = parser.parse_args()

    def modules(root):
        return {os.path.relpath(os.path.join(folder, file), root)[:-7]
                for folder, _, files in os.walk(root) for file in files if file.endswith(".iyimod")}

    one, other = modules(options.hosted), modules(options.port)
    names = [name for name in sorted(one | other) if options.only in (None, name)]
    read = {}
    for name in names:
        if name in one and name in other:
            read[name] = [sections(os.path.join(root, f"{name}.iyimod")) for root in (options.hosted, options.port)]
    # The modules whose travelling bodies differ in nothing but the numbers.
    counted = set()
    if options.temporaries:
        for name, ((_, a), (_, b)) in read.items():
            if a.get("MonoBodies") != b.get("MonoBodies") and renumbered(a) == renumbered(b):
                counted.add(name.replace(os.sep, "/").encode())
    better = set()
    if options.mended:
        for name, ((_, a), (_, b)) in read.items():
            if mended(a, b):
                better.add(name.replace(os.sep, "/").encode())

    def elsewhere(section, one, other):
        """Whether two payloads differ in nothing but the directories their paths stand in."""
        read = {"Header": header, "SourcePositions": places}.get(section)
        return read is not None and one is not None and other is not None and read(one) == read(other)

    def differ(name, section, a, b):
        if a.get(section) == b.get(section) or elsewhere(section, a.get(section), b.get(section)):
            return False
        here = name.replace(os.sep, "/").encode()
        if here in better and section in ("Hashes", "Exports", "MonoBodies", "SourcePositions", "Reopened"):
            return False
        if section in ("MonoBodies", "SourcePositions"):
            return here not in counted
        if section == "Hashes" and here in counted:
            mine, theirs = [[r.text() for _ in range(3)] for r in (Reader(a[section]), Reader(b[section]))]
            return (mine[0], mine[2]) != (theirs[0], theirs[2])
        if section == "Imports" and (counted or better):
            blank = [([[to, b"" if to in better else face, b"" if to in counted or to in better else body, handed] for to, face, body, handed in found], rest)
                     for found, rest in (edges(a[section]), edges(b[section]))]
            return blank[0] != blank[1]
        return True

    same, forgiven, tally = 0, 0, {}
    for name in names:
        if name not in read:
            print(f"{name}: only {'hosted' if name in one else 'port'}")
            tally["missing"] = tally.get("missing", 0) + 1
            continue
        (data, a), (theirs, b) = read[name]
        if data == theirs:
            same += 1
            continue
        found = [section for section in dict.fromkeys([*a, *b]) if differ(name, section, a, b)]
        if not found and list(a) == list(b) and all(a[section] == b[section] or elsewhere(section, a[section], b[section]) for section in a):
            same += 1
            continue
        if not found and list(a) == list(b) and (options.temporaries or options.mended):
            forgiven += name.replace(os.sep, "/").encode() not in better
            continue
        for section in found or ["order"]:
            tally[section] = tally.get(section, 0) + 1
        if options.section and options.section not in found:
            continue
        print(f"{name}: {', '.join(found) or 'the order of the sections'}")
        for section in found if options.v else []:
            if section != "Hashes" and options.section in (None, section):
                print(f"    {section}")
                show(section, a.get(section, b""), b.get(section, b""), options.limit)
    said = "".join(f", {section} {count}" for section, count in sorted(tally.items(), key=lambda entry: -entry[1]))
    extra = f", {forgiven} but for the numbers of temporaries" if options.temporaries else ""
    extra += f", {len(better)} but for what the port mends" if better else ""
    print(f"  {same} of {len(names)} artifacts byte-equal{extra}{said}")
    return 1 if tally else 0


if __name__ == "__main__":
    sys.exit(main())
