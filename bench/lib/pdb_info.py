"""Reads what the program database of a native `--debug` build tells a debugger, with the entries and the names of
dwarf_info.py, so that bench/debug_info.py asks a Windows program what it asks one that carries DWARF. No tool is asked."""

import struct

from .dwarf_info import Dwarf, Entry
from .pdb_lines import Pdb, cstr, u16, u32

FIRST = 0x1000
# The types a debugger knows by their numbers, by the program's names.
SIMPLE = {0x03: "void", 0x30: "Bool", 0x40: "Float32", 0x41: "Float64", 0x68: "Int8", 0x69: "UInt8", 0x70: "char", 0x72: "Int16",
          0x73: "UInt16", 0x74: "Int32", 0x75: "UInt32", 0x76: "Int64", 0x77: "UInt64", 0x78: "Int128", 0x79: "UInt128", 0x7b: "Char"}


def number(data, at):
    """A number of the width it says, and where the next thing is."""
    value = u16(data, at)
    if value < 0x8000:
        return value, at + 2
    form = {0x8000: "<b", 0x8001: "<h", 0x8002: "<H", 0x8003: "<i", 0x8004: "<I", 0x8009: "<q", 0x800A: "<Q"}[value]
    return struct.unpack_from(form, data, at + 2)[0], at + 2 + struct.calcsize(form)


def name_hash(name):
    data, value = name.encode(), 0
    while len(data) >= 4:
        value, data = value ^ u32(data, 0), data[4:]
    if len(data) >= 2:
        value, data = value ^ u16(data, 0), data[2:]
    if data:
        value ^= data[0]
    value |= 0x20202020
    value ^= value >> 11
    return value ^ value >> 16


class CodeView(Dwarf):
    """The one unit of a database."""

    def __init__(self, data):
        self.pdb = Pdb(data)
        self.entries, self.records, self.lists, self.whole = {}, {}, {}, {}
        self.read_types(self.pdb.stream(2))
        self.read_inlined(self.pdb.stream(4))
        self.check_type_hashes(self.pdb.stream(2))
        root = Entry(0, "unit")
        self.units = [root]
        root.children = [entry for entry in self.entries.values() if entry.at >= FIRST and entry.tag in ("struct", "union", "enum") and not entry.forward]
        self.read_symbols(root)
        self.check_sections()

    def check_sections(self):
        """A debugger puts a section's number and an offset together to an address by the headers of the image's sections."""
        streams = self.pdb.stream(3)
        more = 64 + sum(u32(streams, at) for at in (24, 28, 32, 36, 40, 52))
        headers = self.pdb.stream(u16(streams, more + 10)) if u16(streams, more + 10) != 0xffff else None
        if not headers or len(headers) % 40 or headers[:5] != b".text":
            raise ValueError("the database does not say where the image's sections are")

    # ---- the types ----

    def read_types(self, stream):
        at, end = u32(stream, 4), u32(stream, 4) + u32(stream, 16)
        kind = FIRST
        while at < end:
            size = u16(stream, at)
            self.records[kind] = stream[at + 2:at + 2 + size]
            at += 2 + size
            kind += 1
        if at != end or kind != u32(stream, 12):
            raise ValueError("the type records do not end where the stream says")
        for kind in self.records:
            self.read_type(kind)

    def read_inlined(self, stream):
        """The inlined functions, by the numbers their code names them by."""
        self.inlinees, at, end = {}, u32(stream, 4), u32(stream, 4) + u32(stream, 16)
        while at < end:
            kind = u16(stream, at + 2)
            if kind not in (0x1601, 0x1605) or kind == 0x1601 and u32(stream, at + 8) not in self.records:
                raise ValueError("an inlined function has no name or no type")
            # The words that tell two defs of one name apart have a number too.
            self.inlinees[FIRST + len(self.inlinees)] = cstr(stream, at + (12 if kind == 0x1601 else 8))
            at += 2 + u16(stream, at)

    def check_type_hashes(self, stream):
        """A debugger finds a type by the hash of its name, and any other record by that of its bytes."""
        hashes, table = self.pdb.stream(u16(stream, 20)), []
        for k in range(256):
            for _ in range(8):
                k = k >> 1 ^ (0xEDB88320 if k & 1 else 0)
            table.append(k)
        for kind, data in self.records.items():
            entry = self.entries.get(kind)
            if entry is not None and entry.tag in ("struct", "union", "enum") and not entry.forward:
                value = name_hash(entry.name)
            else:
                value = 0
                for byte in struct.pack("<H", len(data)) + data:
                    value = value >> 8 ^ table[(value ^ byte) & 255]
            if u32(hashes, 4 * (kind - FIRST)) != value % u32(stream, 28):
                raise ValueError(f"type {kind:#x} is under another hash than its own")

    def check_name_hashes(self, table, records):
        """The names a debugger looks up: each record is in the bucket of its name, and none is left out."""
        size, found = u32(table, 8), {}
        bits, starts = 16 + size, 16 + size + 516
        filled = [k for k in range(4096) if table[bits + k // 8] >> k % 8 & 1]
        for n, bucket in enumerate(filled):
            start = u32(table, starts + 4 * n) // 12
            end = u32(table, starts + 4 * (n + 1)) // 12 if n + 1 < len(filled) else size // 8
            found.update({u32(table, 16 + 8 * at) - 1: bucket for at in range(start, end)})
        at = count = 0
        while at < len(records):
            name = cstr(records, at + {0x110D: 14, 0x1125: 14, 0x1108: 8}[u16(records, at + 2)])
            if found.get(at) != name_hash(name) % 4096:
                raise ValueError(f"{name} is in bucket {found.get(at)}")
            at += 2 + u16(records, at)
            count += 1
        if count != len(found):
            raise ValueError(f"the table of names has {len(found)} of {count}")

    def read_type(self, kind):
        data = self.records[kind]
        leaf = u16(data, 0)
        for named in self.referred(leaf, data):
            if named >= FIRST and named >= kind:
                raise ValueError(f"type {kind:#x} names {named:#x}, which does not come before it")
        if leaf in (0x1505, 0x1506, 0x1507):
            entry = Entry(kind, {0x1505: "struct", 0x1506: "union", 0x1507: "enum"}[leaf])
            entry.forward = bool(u16(data, 4) & 0x80)
            if leaf == 0x1507:
                entry.type, members, at = u32(data, 6), u32(data, 10), 14
            else:
                members, at = u32(data, 6), 18 if leaf == 0x1505 else 10
                entry.size, at = number(data, at)
            entry.name = cstr(data, at)
            entry.children = [] if entry.forward else self.members(members)
            if not entry.forward:
                if entry.name in self.whole:
                    raise ValueError(f"two types are named {entry.name}")
                self.whole[entry.name] = entry
                if len(entry.children) & 0xffff != u16(data, 2):
                    raise ValueError(f"{entry.name} counts {u16(data, 2)} members and has {len(entry.children)}")
        elif leaf == 0x1002:
            entry = Entry(kind, "pointer")
            entry.type = u32(data, 2)
        elif leaf == 0x1503:
            entry = Entry(kind, "array")
            entry.type = u32(data, 2)
            entry.size, _ = number(data, 10)
            bound = Entry(kind, "bound")
            if entry.size != 1:
                bound.count = entry.size
            entry.children = [bound]
        elif leaf == 0x1008:
            entry = Entry(kind, "function type")
            entry.type, entry.takes = u32(data, 2), self.arguments(u32(data, 10))
        else:
            return
        self.entries[kind] = entry

    @staticmethod
    def referred(leaf, data):
        """The types a record names."""
        places = {0x1505: (6,), 0x1506: (6,), 0x1507: (6, 10), 0x1002: (2,), 0x1503: (2,), 0x1008: (2, 10)}
        return [u32(data, at) for at in places.get(leaf, ())]

    def arguments(self, kind):
        data = self.records[kind]
        return [u32(data, 6 + 4 * k) for k in range(u32(data, 2))]

    def members(self, kind):
        data, at, found = self.records[kind], 2, []
        while at < len(data):
            if data[at] >= 0xf0:
                at += data[at] & 15
                continue
            leaf = u16(data, at)
            if leaf == 0x1404:
                return found + self.members(u32(data, at + 4))
            member = Entry(kind, "member" if leaf == 0x150d else "enumerator")
            if leaf == 0x150d:
                member.type = u32(data, at + 4)
                member.offset, at = number(data, at + 8)
            elif leaf == 0x1502:
                member.value, at = number(data, at + 4)
            else:
                raise ValueError(f"a list of fields has a {leaf:#x}")
            member.name = cstr(data, at)
            at += len(member.name.encode()) + 1
            found.append(member)
        return found

    def type_of(self, entry):
        """The entry's type: a forward reference is the whole one, and a type of the format's own one with the program's name."""
        if not hasattr(entry, "type"):
            return None
        kind = entry.type
        if kind < FIRST:
            made = Entry(kind, "base")
            made.name = SIMPLE[kind & 0xff]
            if kind & 0x700:
                pointer = Entry(kind, "pointer")
                pointer.type = kind & 0xff
                return pointer
            return made
        found = self.entries[kind]
        return self.whole.get(found.name, found) if getattr(found, "forward", False) else found

    # ---- the symbols ----

    def read_symbols(self, root):
        streams = self.pdb.stream(3)
        module = 64
        stream, size = u16(streams, module + 34), u32(streams, module + 36)
        data = self.pdb.stream(stream)
        self.begins = self.inlined_begins(data[size:])
        at, open_entries, ends, self.starts, listed = 4, [root], [], {}, set()
        while at < size:
            length, kind = u16(data, at), u16(data, at + 2)
            if at % 4 or length < 2:
                raise ValueError("a symbol record is not where one can be")
            self.starts[at] = kind
            body = at + 4
            if kind == 0x1101:
                root.name = cstr(data, body + 4)
            elif kind in (0x1110, 0x1103):
                entry = Entry(at, "function" if kind == 0x1110 else "scope")
                if kind == 0x1110:
                    entry.high, entry.begins, entry.type = u32(data, body + 12), u32(data, body + 16), u32(data, body + 24)
                    entry.low, entry.section, entry.name = u32(data, body + 28), u16(data, body + 32), cstr(data, body + 35)
                    parent = 0
                else:
                    entry.high, entry.low, entry.section = u32(data, body + 8), u32(data, body + 12), u16(data, body + 16)
                    parent = open_entries[-1].at
                if u32(data, body) != parent:
                    raise ValueError(f"the scope at {at} says it lies in {u32(data, body)} and lies in {parent}")
                if kind == 0x1103:
                    self.check_order(open_entries[-1], entry.low)
                ends.append(u32(data, body + 4))
                open_entries[-1].children.append(entry)
                open_entries.append(entry)
            elif kind == 0x113e:
                entry = Entry(at, "argument" if u16(data, body + 4) & 1 else "variable")
                entry.type, entry.gone, entry.places = u32(data, body), bool(u16(data, body + 4) & 0x100), []
                entry.name = cstr(data, body + 6)
                kept = self.type_of(entry)
                if entry.tag == "argument" and kept.tag in ("struct", "union", "array") and kept.size not in (0, 1, 2, 4, 8):
                    raise ValueError(f"{entry.name} is told of as an argument, which Microsoft's debugger takes for the address of its {kept.size} bytes")
                open_entries[-1].children.append(entry)
            elif kind == 0x1145:
                register, _, offset, start, _, count = struct.unpack_from("<HHiIHH", data, body)
                open_entries[-1].children[-1].places.append((register, offset, start, start + count))
            elif kind == 0x1141:
                register, _, start, _, count = struct.unpack_from("<HHIHH", data, body)
                open_entries[-1].children[-1].places.append((register, None, start, start + count))
            elif kind == 0x1177:
                register, _, offset, _, start, _, count = struct.unpack_from("<HHiiIHH", data, body)
                open_entries[-1].children[-1].places.append((register, offset, start, start + count))
            elif kind == 0x114D:
                entry = Entry(at, "inlined")
                entry.name = self.inlinees[u32(data, body + 8)]
                if (next(held for held in open_entries if held.tag == "function").at, u32(data, body + 8)) not in listed:
                    raise ValueError(f"{entry.name} is not among the functions inlined there, by which Microsoft's debugger shows its frame")
                if u32(data, body) != open_entries[-1].at:
                    raise ValueError(f"the inlined function at {at} says it lies in {u32(data, body)}")
                around = next(held for held in reversed(open_entries) if held.tag == "function")
                entry.spans, steps = self.annotated(data[body + 12:at + 2 + length], around)
                entry.file, line = self.begins[u32(data, body + 8)]
                entry.lines = {line + step for step in steps}
                self.check_order(open_entries[-1], entry.spans[0][0])
                ends.append(u32(data, body + 4))
                open_entries[-1].children.append(entry)
                open_entries.append(entry)
            elif kind in (6, 0x114E):
                if ends.pop() != at or (kind == 0x114E) != (open_entries[-1].tag == "inlined"):
                    raise ValueError(f"the scope that ends at {at} says it ends elsewhere")
                open_entries.pop()
            elif kind == 0x1168:
                listed.update((open_entries[-1].at, u32(data, body + 4 + 4 * k)) for k in range(u32(data, body)))
            elif kind not in (0x113c, 0x1012):
                raise ValueError(f"a symbol record of kind {kind:#x}")
            at += 2 + length
        if len(open_entries) != 1:
            raise ValueError("a function's scope has no end")
        records = self.pdb.stream(u16(streams, 20))
        self.check_name_hashes(self.pdb.stream(u16(streams, 12)), records)
        at = 0
        while at < len(records):
            length, kind = u16(records, at), u16(records, at + 2)
            if kind == 0x110d:
                entry = Entry(at, "variable")
                entry.type, entry.low, entry.section, entry.name = u32(records, at + 4), u32(records, at + 8), u16(records, at + 12), cstr(records, at + 14)
                root.children.append(entry)
            elif kind == 0x1125 and self.starts.get(u32(records, at + 8)) != 0x1110:
                raise ValueError(f"{cstr(records, at + 14)} is said to be at {u32(records, at + 8)}, where no function is")
            at += 2 + length

    def inlined_begins(self, data):
        """The file and the line each inlined function begins at, by its number."""
        parts, at = {}, 0
        while at + 8 <= len(data):
            kind, size = u32(data, at), u32(data, at + 4)
            parts.setdefault(kind, data[at + 8:at + 8 + size])
            at += 8 + (size + 3) // 4 * 4
        held, names, checks = parts.get(0xF6, b"\0\0\0\0"), self.pdb.stream(5), parts.get(0xF4)
        return {u32(held, k): (cstr(names, 12 + u32(checks, u32(held, k + 4))), u32(held, k + 8)) for k in range(4, len(held), 12)}

    @staticmethod
    def check_order(around, low):
        """Microsoft's debugger looks no further than the first scope that begins behind the place it asks for."""
        before = [entry.low if entry.tag == "scope" else entry.spans[0][0] for entry in around.children if entry.tag in ("scope", "inlined")]
        if before and before[-1] > low:
            raise ValueError(f"a scope at {low} comes behind one at {before[-1]}")

    @staticmethod
    def annotated(data, function):
        """The code of an inlined function and its lines from the first one on, by the steps that tell of it."""
        at, offset, spans, start, line, lines = 0, 0, [], None, None, set()

        def value():
            nonlocal at
            first = data[at]
            width = 1 if first < 0x80 else 2 if first < 0xC0 else 4
            found = int.from_bytes(data[at:at + width], "big") & {1: 0x7F, 2: 0x3FFF, 4: 0x1FFFFFFF}[width]
            at += width
            return found

        while at < len(data) and data[at]:
            step = value()
            if step == 3 and line is None:
                raise ValueError(f"an inlined function in {function.name} has code ahead of its first line, which lldb counts wrongly")
            if step == 3:
                offset += value()
                start = offset if start is None else start
                lines.add(line)
            elif step == 4:
                offset += value()
                spans.append((function.low + start, function.low + offset))
                start = None
            elif step == 6:
                on = value()
                line = (line or 0) + (-(on >> 1) if on & 1 else on >> 1)
            else:
                raise ValueError(f"an inlined function's code has a step {step}")
        if start is not None or any(a >= b or b > function.low + function.high for a, b in spans) or not spans:
            raise ValueError(f"an inlined function's code is {spans} in {function.name}")
        return spans, lines

    def last_place(self, function, entry):
        return max(end for _, end in self.places(entry))

    def places(self, entry):
        return [(place[2], place[3]) for place in entry.places]

    def address(self, file, line):
        """The first code of *line* a debugger may stop at behind the arguments' own: its place in the code's section."""
        streams = self.pdb.stream(3)
        data, at = self.pdb.stream(u16(streams, 64 + 34)), u32(streams, 64 + 36)
        end = at + u32(streams, 64 + 44)
        names, checks, found = self.pdb.stream(5), None, []
        while at < end:
            kind, size = u32(data, at), u32(data, at + 4)
            if kind == 0xF4:
                checks = at + 8
            if kind == 0xF2:
                found.append((at + 8, size))
            at += 8 + (size + 3) // 4 * 4
        functions = {function.low: function for function in self.units[0].direct("function")}
        best = None
        for start, size in found:
            function, block = functions[u32(data, start)], start + 12
            while block < start + size:
                name = cstr(names, 12 + u32(data, checks + u32(data, block)))
                for k in range(u32(data, block + 4)):
                    offset, word = u32(data, block + 12 + 8 * k), u32(data, block + 16 + 8 * k)
                    if name.replace("\\", "/").endswith("/" + file) and word & 0xffffff == line and word >> 31 and offset >= function.begins:
                        best = min(best or function.low + offset, function.low + offset)
                block += u32(data, block + 8)
        if best is None:
            raise KeyError(f"{file}:{line}")
        return best

    def runs(self, scope, unit):
        return scope.spans if scope.tag == "inlined" else [(scope.low, scope.low + scope.high)]
