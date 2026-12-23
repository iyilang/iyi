#!/usr/bin/env python3
"""Reads the unwind and line tables of an ELF64 executable the way std/debug's walk does, and prints them.

    elf_tables.py EXECUTABLE

For each function of `.symtab`, in address order: its name as `.debug_info` gives it (else `.symtab`'s), and the
changes along it of the CFA rule (`.eh_frame`, found through `.eh_frame_hdr` and the PT_GNU_EH_FRAME program header)
and of the source place (`.debug_line`). The tables are checked as they are read: the header's search table is sorted
and as long as `.eh_frame` has FDEs, and each of its rows names an FDE that starts where the row says. Read by
bench/native_backtrace_exercise.sh, which holds the output to a reviewed copy, so a writer that moves a row, drops a
program header or leaves the table unsorted fails on any host with python3."""

import struct
import sys


def fail(message):
    print("FAIL: " + message)
    sys.exit(1)


def uleb(data, at):
    value = 0
    shift = 0
    while True:
        byte = data[at]
        at += 1
        value |= (byte & 0x7F) << shift
        shift += 7
        if byte < 0x80:
            return value, at


def sleb(data, at):
    value = 0
    shift = 0
    while True:
        byte = data[at]
        at += 1
        value |= (byte & 0x7F) << shift
        shift += 7
        if byte < 0x80:
            if byte & 0x40:
                value -= 1 << shift
            return value, at


def cstr(data, at):
    end = data.index(b"\0", at)
    return data[at:end].decode(), end + 1


class Elf:
    def __init__(self, data):
        self.data = data
        if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] != 1:
            fail("not a little-endian ELF64 file")
        self.machine = struct.unpack_from("<H", data, 18)[0]
        phoff, shoff = struct.unpack_from("<QQ", data, 32)[0], struct.unpack_from("<Q", data, 40)[0]
        phentsize, phnum, shentsize, shnum, shstrndx = struct.unpack_from("<HHHHH", data, 54)
        self.phdrs = [struct.unpack_from("<IIQQQQQQ", data, phoff + i * phentsize) for i in range(phnum)]
        raw = [struct.unpack_from("<IIQQQQIIQQ", data, shoff + i * shentsize) for i in range(shnum)]
        names = raw[shstrndx]
        self.sections = {}
        for r in raw:
            name = cstr(data, names[4] + r[0])[0]
            self.sections[name] = r

    def section(self, name):
        r = self.sections.get(name)
        if r is None:
            return b"", 0
        return self.data[r[4]:r[4] + r[5]], r[3]

    def symbols(self):
        table, _ = self.section(".symtab")
        strings, _ = self.section(".strtab")
        out = []
        for i in range(0, len(table), 24):
            name, info, other, shndx, value, size = struct.unpack_from("<IBBHQQ", table, i)
            if info & 0xF == 2 and shndx != 0:
                out.append((value, size, cstr(strings, name)[0]))
        return sorted(out)


def read_encoded(data, at, enc, base_addr, hdr_addr=None):
    fmt = enc & 0x0F
    if fmt == 0x0B:
        value = struct.unpack_from("<i", data, at)[0]
        size = 4
    elif fmt == 0x03:
        value = struct.unpack_from("<I", data, at)[0]
        size = 4
    elif fmt == 0x04 or fmt == 0x00:
        value = struct.unpack_from("<Q", data, at)[0]
        size = 8
    else:
        fail("an encoding this reader does not know: 0x%x" % enc)
    app = enc & 0x70
    if app == 0x10:
        value += base_addr + at
    elif app == 0x30:
        value += hdr_addr
    return value, at + size


def unwind(elf):
    """The FDEs of `.eh_frame`: (start, size, cie, program offset, program end) and the CIE table."""
    frame, frame_addr = elf.section(".eh_frame")
    at = 0
    cies = {}
    fdes = []
    while at + 4 <= len(frame):
        length = struct.unpack_from("<I", frame, at)[0]
        if length == 0:
            break
        body = at + 4
        end = body + length
        ident = struct.unpack_from("<I", frame, body)[0]
        if ident == 0:
            version = frame[body + 4]
            aug, p = cstr(frame, body + 5)
            code, p = uleb(frame, p)
            data_align, p = sleb(frame, p)
            if version == 1:
                ra = frame[p]
                p += 1
            else:
                ra, p = uleb(frame, p)
            encoding = 0
            if aug.startswith("z"):
                alen, p = uleb(frame, p)
                q = p
                for letter in aug[1:]:
                    if letter == "R":
                        encoding = frame[q]
                        q += 1
                    else:
                        fail("an augmentation this reader does not know: " + aug)
                p += alen
            cies[at] = (code, data_align, ra, encoding, p, end)
        else:
            cie_at = body - ident
            cie = cies[cie_at]
            start, p = read_encoded(frame, body + 4, cie[3], frame_addr)
            size = struct.unpack_from("<I", frame, p)[0]
            p += 4
            alen, p = uleb(frame, p)
            p += alen
            fdes.append((start, size, cie_at, p, end, at + frame_addr))
        at = end
    return frame, frame_addr, cies, fdes


def cfa_rows(frame, cies, fde, machine):
    """(offset, rule) changes of the CFA along an FDE, and of the place x86_64's rbp is saved at."""
    start, size, cie_at, p, end, _ = fde
    code, data_align, ra, enc, cie_p, cie_end = cies[cie_at]
    names = {7: "rsp", 6: "rbp", 31: "sp", 29: "x29"}
    state = {"reg": None, "off": 0, "rbp": None}

    def rule():
        place = "" if state["rbp"] is None else " rbp@cfa%+d" % state["rbp"]
        return "%s+%d%s" % (names.get(state["reg"], "r%d" % state["reg"]), state["off"], place)

    saved = []
    rows = []
    loc = 0

    def run(at, stop, record):
        nonlocal loc
        while at < stop:
            op = frame[at]
            at += 1
            high = op & 0xC0
            if high == 0x40:
                loc += (op & 0x3F) * code
                continue
            if high == 0x80:
                factored, at = uleb(frame, at)
                if ra == 16 and op & 0x3F == 6:
                    state["rbp"] = factored * data_align
                if not record:
                    continue
                rows.append((loc, rule()))
                continue
            if high == 0xC0:
                continue
            if op == 0x00:
                continue
            if op == 0x02:
                loc += frame[at] * code
                at += 1
            elif op == 0x03:
                loc += struct.unpack_from("<H", frame, at)[0] * code
                at += 2
            elif op == 0x04:
                loc += struct.unpack_from("<I", frame, at)[0] * code
                at += 4
            elif op == 0x0C:
                state["reg"], at = uleb(frame, at)
                state["off"], at = uleb(frame, at)
            elif op == 0x0D:
                state["reg"], at = uleb(frame, at)
            elif op == 0x0E:
                state["off"], at = uleb(frame, at)
            elif op == 0x0A:
                saved.append(dict(state))
            elif op == 0x0B:
                state.update(saved.pop())
            elif op == 0x05:
                _, at = uleb(frame, at)
                _, at = uleb(frame, at)
            elif op == 0x06 or op == 0x07 or op == 0x08:
                _, at = uleb(frame, at)
            else:
                fail("a CFA instruction this reader does not know: 0x%x" % op)
            if record:
                rows.append((loc, rule()))
        return at

    run(cie_p, cie_end, False)
    rows.append((0, rule()))
    run(p, end, True)
    merged = []
    for off, text in rows:
        if merged and merged[-1][0] == off:
            merged[-1] = (off, text)
        elif not merged or merged[-1][1] != text:
            merged.append((off, text))
    return merged


def check_header(elf, fdes):
    hdr, hdr_addr = elf.section(".eh_frame_hdr")
    program = [p for p in elf.phdrs if p[0] == 0x6474E550]
    if not program:
        fail("no PT_GNU_EH_FRAME program header")
    if program[0][3] != hdr_addr:
        fail("PT_GNU_EH_FRAME is not at .eh_frame_hdr")
    if hdr[0] != 1 or hdr[3] != 0x3B:
        fail("the search table is not version 1 with datarel sdata4 rows")
    _, p = read_encoded(hdr, 4, hdr[1], hdr_addr)
    count, p = read_encoded(hdr, p, hdr[2], hdr_addr)
    if count != len(fdes):
        fail("the header counts %d descriptions and .eh_frame has %d" % (count, len(fdes)))
    previous = -1
    by_start = {f[0]: f for f in fdes}
    for k in range(count):
        start, fde_at = struct.unpack_from("<ii", hdr, p + 8 * k)
        start += hdr_addr
        fde_at += hdr_addr
        if start <= previous:
            fail("the search table is not sorted at row %d" % k)
        previous = start
        if start not in by_start or by_start[start][5] != fde_at:
            fail("row %d names no description that starts at 0x%x" % (k, start))
    return count


def line_rows(elf):
    """Every row of every unit of `.debug_line`: (address, file path, line, column), and each sequence's end."""
    data, _ = elf.section(".debug_line")
    rows = []
    at = 0
    while at + 4 <= len(data):
        length = struct.unpack_from("<I", data, at)[0]
        unit_end = at + 4 + length
        version = struct.unpack_from("<H", data, at + 4)[0]
        if version != 4:
            fail("a line table of version %d" % version)
        header_len = struct.unpack_from("<I", data, at + 6)[0]
        program = at + 10 + header_len
        min_inst, _, _, line_base, line_range, opcode_base = struct.unpack_from("<BBBbBB", data, at + 10)
        p = at + 16 + opcode_base - 1
        dirs = [""]
        while data[p] != 0:
            name, p = cstr(data, p)
            dirs.append(name)
        p += 1
        files = [None]
        while data[p] != 0:
            name, p = cstr(data, p)
            d, p = uleb(data, p)
            _, p = uleb(data, p)
            _, p = uleb(data, p)
            files.append(dirs[d] + "/" + name if dirs[d] else name)
        p = program
        address, file, line, column = 0, 1, 1, 0
        while p < unit_end:
            op = data[p]
            p += 1
            emit = False
            if op >= opcode_base:
                adj = op - opcode_base
                address += (adj // line_range) * min_inst
                line += line_base + adj % line_range
                emit = True
            elif op == 0:
                n, p = uleb(data, p)
                sub = data[p]
                if sub == 1:
                    rows.append((address, None, 0, 0))
                    address, file, line, column = 0, 1, 1, 0
                elif sub == 2:
                    address = struct.unpack_from("<Q", data, p + 1)[0]
                p += n
            elif op == 1:
                emit = True
            elif op == 2:
                v, p = uleb(data, p)
                address += v * min_inst
            elif op == 3:
                v, p = sleb(data, p)
                line += v
            elif op == 4:
                file, p = uleb(data, p)
            elif op == 5:
                column, p = uleb(data, p)
            elif op in (6, 7, 10, 11):
                pass
            elif op == 8:
                address += ((255 - opcode_base) // line_range) * min_inst
            elif op == 9:
                address += struct.unpack_from("<H", data, p)[0]
                p += 2
            elif op == 12:
                _, p = uleb(data, p)
            if emit:
                rows.append((address, files[file], line, column))
        at = unit_end
    return rows


def subprogram_names(elf):
    """DW_AT_name of each subprogram DIE by low_pc, as std/debug's `subprogram_names` reads them."""
    info, _ = elf.section(".debug_info")
    abbrev, _ = elf.section(".debug_abbrev")
    strings, _ = elf.section(".debug_str")
    names = {}
    at = 0
    while at + 11 <= len(info):
        length = struct.unpack_from("<I", info, at)[0]
        end = at + 4 + length
        abbrev_at = struct.unpack_from("<I", info, at + 6)[0]
        table = {}
        a = abbrev_at
        while True:
            code, a = uleb(abbrev, a)
            if code == 0:
                break
            tag, a = uleb(abbrev, a)
            a += 1
            specs = []
            while True:
                attr, a = uleb(abbrev, a)
                form, a = uleb(abbrev, a)
                if attr == 0 and form == 0:
                    break
                specs.append((attr, form))
            table[code] = (tag, specs)
        p = at + 11
        while p < end:
            code, p = uleb(info, p)
            if code == 0:
                continue
            tag, specs = table[code]
            attrs = {}
            for attr, form in specs:
                if form == 0x01:
                    value = struct.unpack_from("<Q", info, p)[0]
                    p += 8
                elif form == 0x06 or form == 0x17:
                    value = struct.unpack_from("<I", info, p)[0]
                    p += 4
                elif form == 0x0E:
                    off = struct.unpack_from("<I", info, p)[0]
                    p += 4
                    value = cstr(strings, off)[0]
                elif form == 0x08:
                    value, p = cstr(info, p)
                else:
                    fail("a DWARF form this reader does not know: 0x%x" % form)
                attrs[attr] = value
            if tag == 0x2E and 0x11 in attrs:
                names[attrs[0x11]] = (attrs.get(0x03, ""), attrs.get(0x12, 0))
        at = end
    return names


def saved_rbp(code):
    """(place from the CFA, offset behind the save) of rbp in the prologue of an x86_64 function that pushes no frame
    record: the stack adjustments, the touches of a large frame's pages and the stores of the registers it keeps."""
    at, frame = 0, 0
    while at < len(code):
        op = code[at : at + 4]
        if op[:3] == b"\x48\x83\xec":
            frame += op[3]
            at += 4
        elif op[:3] == b"\x48\x81\xec":
            frame += struct.unpack_from("<i", code, at + 3)[0]
            at += 7
        elif op == b"\x48\x83\x0c\x24":
            at += 5
        elif op[0] in (0x48, 0x4C) and op[1] == 0x89 and op[2] & 0x07 == 4 and op[2] < 0xC0 and op[3] == 0x24:
            wide = op[2] >> 6
            place = 0 if wide == 0 else struct.unpack_from("<b" if wide == 1 else "<i", code, at + 4)[0]
            at += {0: 4, 1: 5, 2: 8}[wide]
            if op[0] == 0x48 and op[2] >> 3 & 7 == 5:
                return place - frame - 8, at
        else:
            break
    return None


def check_rbp(elf):
    """Holds every function to its row: rbp's place is stated where the prologue stores it, and nowhere else."""
    frame, _, cies, fdes = unwind(elf)
    text, text_addr = elf.section(".text")
    count = 0
    for fde in fdes:
        code = text[fde[0] - text_addr : fde[0] - text_addr + fde[1]]
        if len(code) < 4 or code[0] == 0x55:
            continue
        stated = [(int(rule.split("rbp@cfa")[1]), loc) for loc, rule in cfa_rows(frame, cies, fde, elf.machine) if "rbp@cfa" in rule]
        saved = saved_rbp(code)
        if saved != (stated[0] if stated else None) or any(place != saved[0] for place, _ in stated):
            fail("the function at 0x%x saves rbp at %s and its unwind row says %s" % (fde[0], saved, stated[:1]))
        count += saved is not None
    if count == 0:
        fail("no function keeps rbp")
    print("%d of %d functions keep rbp in the frame, each where its unwind row says" % (count, len(fdes)))


def main():
    if sys.argv[1] == "--rbp":
        return check_rbp(Elf(open(sys.argv[2], "rb").read()))
    elf = Elf(open(sys.argv[1], "rb").read())
    frame, frame_addr, cies, fdes = unwind(elf)
    count = check_header(elf, fdes)
    rows = line_rows(elf)
    names = subprogram_names(elf)
    by_start = {f[0]: f for f in fdes}
    print("unwind table: %d descriptions, sorted" % count)
    for value, size, name in elf.symbols():
        shown = names.get(value, (name, 0))[0]
        print("%s (%s) %d bytes" % (shown, name, size))
        fde = by_start.get(value)
        if fde:
            print("  cfa: " + ", ".join("+%d %s" % row for row in cfa_rows(frame, cies, fde, elf.machine)))
        mine = [r for r in rows if (r[1] is not None and value <= r[0] < value + size) or (r[1] is None and r[0] == value + size)]
        for i, (addr, path, line, column) in enumerate(mine):
            if path is None:
                print("  end +%d" % (addr - value))
            else:
                print("  +%d %s:%d:%d" % (addr - value, path, line, column))


main()
