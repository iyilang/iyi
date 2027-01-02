#!/usr/bin/env python3
"""llvm-readobj's view of a COFF object, in the lines `obj_coff list` prints.

    python3 listing.py OBJECT READOBJ.txt

READOBJ.txt is `llvm-readobj --sections --symbols --relocs OBJECT`. The
sections, symbols and relocations are llvm-readobj's reading; the addend of
each relocation is read here from the object's own bytes, since the format
keeps it in the field the relocation applies to and llvm-readobj does not
print it: the stored value, less 4 for a displacement (REL32), which measures
from the end of its field.

`--respell N` instead rewrites OBJECT to stdout's path argument with every
N-th REL32 respelled as one of REL32_1 to REL32_5 and its stored value raised
by that distance, which names the same place:

    python3 listing.py --respell N OBJECT OUT
"""
import re
import struct
import sys

WIDTH = {"IMAGE_REL_AMD64_ADDR64": 8, "IMAGE_REL_AMD64_SECTION": 2}
SPECIAL = {"IMAGE_SYM_UNDEFINED": 0, "IMAGE_SYM_ABSOLUTE": -1, "IMAGE_SYM_DEBUG": -2}


def blocks(text, head):
    """The brace-balanced bodies of every `head {` in llvm-readobj's output, outermost only."""
    out = []
    # Not splitlines: a name can hold any byte.
    lines = text.split("\n")
    i = 0
    while i < len(lines):
        if lines[i].strip() == head + " {":
            depth, body = 1, []
            i += 1
            while i < len(lines) and depth:
                stripped = lines[i].strip()
                # A line of a multi-line name can end in a brace: a block opens with a word and a brace.
                if re.fullmatch(r"\s+\w+ \{", lines[i]):
                    depth += 1
                elif stripped == "}" and lines[i].startswith(" "):
                    depth -= 1
                if depth:
                    body.append(lines[i])
                i += 1
            out.append(body)
        else:
            i += 1
    return out


def field(body, name, default=None):
    for line in body:
        stripped = line.strip()
        if stripped.startswith(name + ": "):
            return stripped[len(name) + 2:]
    if default is None:
        raise ValueError(f"llvm-readobj printed no {name}")
    return default


def symbol_name(body):
    """A symbol's name. llvm-readobj prints a name's line breaks as they are (a string constant is named by
    its text), so the name runs to the line that states the value."""
    for i, line in enumerate(body):
        if line.lstrip().startswith("Name: "):
            end = next(j for j in range(i + 1, len(body)) if body[j].startswith("    Value: "))
            return "\n".join([line.lstrip()[6:], *body[i + 1:end]])
    raise ValueError("llvm-readobj printed no symbol name")


def number(text):
    """`Name (0x2)` or `0x2` or `2`: the number."""
    match = re.search(r"\((-?(?:0x[0-9A-Fa-f]+|\d+))\)\s*$", text)
    word = match.group(1) if match else text.split()[0]
    return int(word, 0)


def listing(path, readobj):
    data = open(path, "rb").read()
    # Latin-1 keeps every byte of a name as it is, and gives it back the same on the way out.
    text = open(readobj, encoding="latin-1", newline="").read().replace("\r", "")
    lines = []
    sections = {}
    for body in blocks(text, "Section"):
        index = int(field(body, "Number"))
        name = field(body, "Name").rsplit(" (", 1)[0]
        ch = next(int(re.search(r"\((0x[0-9A-Fa-f]+)\)", line).group(1), 0) for line in body if line.strip().startswith("Characteristics ["))
        sections[index] = (name, int(field(body, "PointerToRawData"), 0))
        lines.append(f"section {index} {name} size {field(body, 'RawDataSize')} relocs {field(body, 'RelocationCount')} characteristics {ch}")
    raw = 0
    for body in blocks(text, "Symbol"):
        name = symbol_name(body)
        section = field(body, "Section")
        place = SPECIAL.get(section.split(" ")[0])
        if place is None:
            place = number(section)
        kind = number(field(body, "BaseType")) | number(field(body, "ComplexType")) << 4
        cls = number(field(body, "StorageClass"))
        aux = int(field(body, "AuxSymbolCount"))
        detail = ""
        if any(line.strip() == "AuxSectionDef {" for line in body):
            detail = (f" length {field(body, 'Length')} relocs {field(body, 'RelocationCount')}"
                      f" checksum {int(field(body, 'Checksum'), 0)} number {field(body, 'Number')}"
                      f" selection {number(field(body, 'Selection'))}")
        elif any(line.strip() == "AuxWeakExternal {" for line in body):
            detail = f" linked {field(body, 'Linked')} search {number(field(body, 'Search'))}"
        elif any(line.strip() == "AuxFileRecord {" for line in body):
            detail = f" file {field(body, 'FileName')}"
        lines.append(f"symbol {raw} {name} value {field(body, 'Value')} section {place} type {kind} class {cls}{detail}")
        raw += 1 + aux
    relocations = text[text.index("Relocations ["):] if "Relocations [" in text else ""
    current = None
    rows, open_row = [], None
    for line in relocations.split("\n"):
        if open_row is not None:
            line, open_row = open_row + "\n" + line, None
        if re.match(r"\s*0x[0-9A-Fa-f]+ IMAGE_REL_\S+ ", line) and not re.search(r" \(\d+\)$", line):
            open_row = line
            continue
        rows.append(line)
    for line in rows:
        head = re.match(r"\s*Section \((\d+)\) (.*) \{$", line)
        if head:
            current = int(head.group(1))
            continue
        row = re.match(r"\s*(0x[0-9A-Fa-f]+) (IMAGE_REL_\S+) (.*) \((\d+)\)$", line, re.S)
        if row and current is not None:
            offset, kind = int(row.group(1), 0), row.group(2)
            name, base = sections[current]
            width = WIDTH.get(kind, 4)
            stored = int.from_bytes(data[base + offset:base + offset + width], "little", signed=width != 2)
            if kind == "IMAGE_REL_AMD64_REL32":
                stored -= 4
            lines.append(f"reloc {current} {name} {offset} {kind} {row.group(3)} ({row.group(4)}) addend {stored}")
        if line.strip() == "]" and current is not None and not line.startswith(" "):
            break
    return lines


def respell(every, source, dest):
    data = bytearray(open(source, "rb").read())
    nsec = struct.unpack_from("<H", data, 2)[0]
    seen = changed = 0
    for s in range(nsec):
        at = 20 + 40 * s
        raw, rel, count, ch = struct.unpack_from("<I", data, at + 20)[0], struct.unpack_from("<I", data, at + 24)[0], struct.unpack_from("<H", data, at + 32)[0], struct.unpack_from("<I", data, at + 36)[0]
        if ch & 0x1000000 and count == 0xFFFF:
            count = struct.unpack_from("<I", data, rel)[0] - 1
            rel += 10
        for r in range(count):
            offset, _symbol, kind = struct.unpack_from("<IIH", data, rel + 10 * r)
            if kind != 4:
                continue
            seen += 1
            if seen % every:
                continue
            distance = 1 + changed % 5
            stored = struct.unpack_from("<i", data, raw + offset)[0] + distance
            struct.pack_into("<i", data, raw + offset, stored)
            struct.pack_into("<H", data, rel + 10 * r + 8, 4 + distance)
            changed += 1
    open(dest, "wb").write(data)
    print(f"respelled {changed} of {seen} REL32 relocations")
    return 0 if changed >= 5 else 1


def main():
    try:
        if len(sys.argv) == 5 and sys.argv[1] == "--respell":
            return respell(int(sys.argv[2]), sys.argv[3], sys.argv[4])
        if len(sys.argv) != 3:
            print(__doc__, file=sys.stderr)
            return 2
        sys.stdout.reconfigure(encoding="latin-1", newline="\n")
        print("\n".join(listing(sys.argv[1], sys.argv[2])))
        return 0
    except (OSError, ValueError, KeyError, AttributeError, struct.error) as error:
        print(f"CHECK NOT RUN: {error}")
        return 2


if __name__ == "__main__":
    sys.exit(main())
