"""Reads the DWARF 4 `.debug_info` a native `--debug` build carries: in the ELF program on Linux, in the `<program>.dwarf` beside a
Mach-O one. No tool is asked, so a machine without llvm-dwarfdump or a debugger holds the same."""

import struct

TAGS = {0x01: "array", 0x04: "enum", 0x05: "argument", 0x0b: "scope", 0x0d: "member", 0x0f: "pointer", 0x11: "unit", 0x13: "struct",
        0x15: "function type", 0x17: "union", 0x1d: "inlined", 0x21: "bound", 0x24: "base", 0x28: "enumerator", 0x2e: "function", 0x34: "variable",
        0x39: "namespace"}
NAMES = {0x02: "location", 0x03: "name", 0x0b: "size", 0x10: "lines", 0x11: "low", 0x12: "high", 0x13: "language", 0x1c: "value",
         0x25: "producer", 0x37: "count", 0x38: "offset", 0x3a: "file", 0x3b: "line", 0x3c: "declaration", 0x3e: "encoding",
         0x40: "base", 0x49: "type", 0x55: "ranges", 0x58: "call_file", 0x59: "call_line"}


class Entry:
    def __init__(self, at, tag):
        self.at, self.tag, self.children = at, tag, []

    name = None

    def each(self, tag):
        """The entries of *tag* below this one, at any depth."""
        for child in self.children:
            if child.tag == tag:
                yield child
            yield from child.each(tag)

    def direct(self, tag):
        return [child for child in self.children if child.tag == tag]

    def named(self, tag, name):
        return next((child for child in self.each(tag) if child.name == name), None)


def sections(data):
    """The debug sections of an ELF or a Mach-O file, by their names without the dots and underscores in front."""
    found = {}
    if data[:4] == b"\x7fELF":
        at, size, count, names = struct.unpack_from("<Q", data, 0x28)[0], *struct.unpack_from("<HHH", data, 0x3a)
        heads = [struct.unpack_from("<IIQQQQ", data, at + k * size) for k in range(count)]
        for head in heads:
            start = heads[names][4] + head[0]
            name = data[start:data.index(b"\0", start)].decode()
            if name.startswith(".debug_"):
                found[name[1:]] = data[head[4]:head[4] + head[5]]
    elif data[:4] == b"\xcf\xfa\xed\xfe":
        at = 32
        for _ in range(struct.unpack_from("<I", data, 16)[0]):
            command, size = struct.unpack_from("<II", data, at)
            if command == 0x19:
                for k in range(struct.unpack_from("<I", data, at + 64)[0]):
                    section = at + 72 + 80 * k
                    name = data[section:section + 16].rstrip(b"\0").decode()
                    length, start = struct.unpack_from("<QI", data, section + 40)
                    if name.startswith("__debug_"):
                        found[name[2:]] = data[start:start + length]
            at += size
    return found


class Dwarf:
    def __init__(self, data):
        self.sections = sections(data)
        self.info = self.sections.get("debug_info", b"")
        self.at = 0
        self.entries = {}
        self.units = []
        while self.at < len(self.info):
            self.units.append(self.unit())

    def number(self, width):
        value = int.from_bytes(self.info[self.at:self.at + width], "little")
        self.at += width
        return value

    def leb(self, data, at, signed=False):
        value = shift = 0
        while True:
            byte = data[at]
            at += 1
            value |= (byte & 127) << shift
            shift += 7
            if byte < 128:
                return (value - (1 << shift) if signed and byte & 64 else value), at

    def own_leb(self, signed=False):
        value, self.at = self.leb(self.info, self.at, signed)
        return value

    def abbreviations(self, at):
        data, table = self.sections["debug_abbrev"], {}
        while True:
            code, at = self.leb(data, at)
            if code == 0:
                return table
            tag, at = self.leb(data, at)
            has_children, at = data[at], at + 1
            forms = []
            while True:
                attribute, at = self.leb(data, at)
                form, at = self.leb(data, at)
                if attribute == form == 0:
                    break
                forms.append((attribute, form))
            table[code] = (tag, has_children, forms)

    def text(self, at):
        data = self.sections["debug_str"]
        return data[at:data.index(b"\0", at)].decode()

    def value(self, form, unit):
        if form == 0x0e:
            return self.text(self.number(4))
        if form == 0x0f:
            return self.own_leb()
        if form == 0x0d:
            return self.own_leb(True)
        if form == 0x13:
            return unit + self.number(4)
        if form == 0x18:
            length = self.own_leb()
            self.at += length
            return self.info[self.at - length:self.at]
        if form == 0x19:
            return True
        return self.number({0x01: 8, 0x05: 2, 0x06: 4, 0x0b: 1, 0x17: 4}[form])

    def unit(self):
        start = self.at
        end = start + 4 + self.number(4)
        version, table, address = self.number(2), self.number(4), self.number(1)
        if (version, address) != (4, 8):
            raise ValueError(f"a unit of version {version} with addresses of {address} bytes")
        table = self.abbreviations(table)
        open_entries = []
        while self.at < end:
            at, code = self.at, self.own_leb()
            if code == 0:
                open_entries.pop()
                continue
            tag, has_children, forms = table[code]
            entry = Entry(at, TAGS.get(tag, hex(tag)))
            for attribute, form in forms:
                setattr(entry, NAMES.get(attribute, hex(attribute)), self.value(form, start))
            self.entries[at] = entry
            if open_entries:
                open_entries[-1].children.append(entry)
            else:
                root = entry
            if has_children:
                open_entries.append(entry)
        if open_entries or self.at != end:
            raise ValueError("a unit's entries do not end where it does")
        return root

    # ---- what the entries say ----

    def type_of(self, entry):
        """The entry's type; an offset that is no entry's is a KeyError."""
        return self.entries[entry.type] if hasattr(entry, "type") else None

    def fields(self, entry):
        """The struct an entry's type is or points to."""
        kind = self.type_of(entry)
        while kind.tag == "pointer":
            kind = self.type_of(kind)
        return kind

    def spelled(self, kind):
        """A type as C++ would write it."""
        if kind is None:
            return "void"
        if kind.tag == "pointer":
            return self.spelled(self.type_of(kind)) + "*"
        if kind.tag == "array":
            count = getattr(kind.children[0], "count", "")
            return f"{self.spelled(self.type_of(kind))}[{count}]"
        return kind.name or kind.tag

    def places(self, entry):
        """Where a variable is read: "always" at one place, or the runs of code it has one in."""
        return "always" if isinstance(entry.location, bytes) else self.listed(entry.location)

    def last_place(self, function, entry):
        """Where the last code ends that *entry*, a variable of *function*, is read in: that of its list, or of the frame's base."""
        runs = self.places(entry)
        if runs == "always":
            runs = "always" if isinstance(function.base, bytes) else self.listed(function.base)
        return function.low + function.high if runs == "always" else self.units[0].low + max(end for _, end in runs)

    def listed(self, at):
        data, found = self.sections["debug_loc"], []
        while True:
            start, end = struct.unpack_from("<QQ", data, at)
            if start == end == 0:
                return found
            found.append((start, end))
            at += 18 + struct.unpack_from("<H", data, at + 16)[0]

    def runs(self, scope, unit):
        """Where a scope's code is, as (start, end) addresses."""
        if hasattr(scope, "low"):
            return [(scope.low, scope.low + scope.high)]
        data, at, found = self.sections["debug_ranges"], scope.ranges, []
        while True:
            start, end = struct.unpack_from("<QQ", data, at)
            at += 16
            if start == end == 0:
                return found
            found.append((unit.low + start, unit.low + end))
