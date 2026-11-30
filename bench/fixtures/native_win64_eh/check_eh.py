#!/usr/bin/env python3
"""The C++ exception tables of a COFF object for x86_64 Windows, read back and held to what the native backend
states (src/compiler/native/AMD64.md, "Exception funclets"), and to clang's tables for the same IR.

    python3 check_eh.py OBJECT [--twin CLANG_OBJECT] [--dump]

It reads the object with nothing but `struct`. Every function whose unwind data names a handler is found through
.pdata and .xdata; the rows that share one FuncInfo are the function and its funclets, the lowest the function.
From the FuncInfo (`$cppxdata$` in clang's object) it reads the unwind map, the try map, each try's handlers and the
IP-to-state map, and normalises them: states, parent states, which unwind rows run a cleanup, each handler's
adjectives, type descriptor and whether it has a catch object, and the states the IP-to-state map names. For the
native backend's object (always) it requires:

  * every row of such a function: UNWIND_FLAG_EHANDLER and UNWIND_FLAG_UHANDLER, the handler __CxxFrameHandler3, and
    the handler data the function's FuncInfo, whose magic number is 0x19930522;
  * a handler's funclet and a cleanup's are rows of the function, and the IP-to-state map begins at the function's
    first byte at state -1, rises through the function, and has a row at each catch funclet's first byte at a state
    of its try's handlers;
  * each catch funclet's prologue, decoded from .text: `mov [rsp + 16], rdx`, `push rbp`, its pushes and its
    allocation as its unwind codes state them, and `lea rbp, [rdx + n]` with the n of the function's own
    `lea rbp, [rsp + n]`; and its ParentFrameOffset is where the first instruction stored rdx, above the funclet's
    rsp after the prologue: 16 + 8 * pushes + allocation;
  * UnwindHelp is a slot the function's body sets to -2 (`mov r11, -2; mov [rsp + UnwindHelp], r11`) before
    anything else.

With --twin, each such function of OBJECT must have the same normalised tables in CLANG_OBJECT. A failure prints
`decisive: ` and the first thing that is wrong, and exits 1; an unreadable file exits 2; success prints one line.
"""
import struct
import sys

REL_ADDR32NB = 3
MAGIC = 0x19930522


class Wrong(Exception):
    pass


def u16(b, at):
    return struct.unpack_from("<H", b, at)[0]


def u32(b, at):
    return struct.unpack_from("<I", b, at)[0]


def s32(b, at):
    return struct.unpack_from("<i", b, at)[0]


class Coff:
    def __init__(self, path):
        data = open(path, "rb").read()
        if len(data) < 20 or u16(data, 0) != 0x8664:
            raise Wrong("%s is not an x86_64 COFF object" % path)
        nsec, symoff, nsym = u16(data, 2), u32(data, 8), u32(data, 12)
        strtab = symoff + 18 * nsym

        def name_at(raw):
            if raw[:4] == b"\0\0\0\0":
                start = strtab + u32(raw, 4)
                return data[start:data.index(b"\0", start)].decode("latin-1")
            return raw.rstrip(b"\0").decode("latin-1")

        self.sections = []
        for k in range(nsec):
            at = 20 + 40 * k
            name = data[at:at + 8].rstrip(b"\0").decode()
            if name.startswith("/"):
                start = strtab + int(name[1:])
                name = data[start:data.index(b"\0", start)].decode()
            size, ptr, relptr, nrel, chars = u32(data, at + 16), u32(data, at + 20), u32(data, at + 24), u16(data, at + 32), u32(data, at + 36)
            body = data[ptr:ptr + size] if ptr and not chars & 0x80 else b""
            relocs = {}
            for r in range(nrel):
                relocs[u32(data, relptr + 10 * r)] = (u32(data, relptr + 10 * r + 4), u16(data, relptr + 10 * r + 8))
            self.sections.append({"name": name, "bytes": body, "relocs": relocs})
        self.symbols = {}
        k = 0
        while k < nsym:
            at = symoff + 18 * k
            self.symbols[k] = {"name": name_at(data[at:at + 8]), "value": u32(data, at + 8),
                               "section": struct.unpack_from("<h", data, at + 12)[0], "type": u16(data, at + 14)}
            k += 1 + data[at + 17]

    def section(self, name):
        for k, s in enumerate(self.sections):
            if s["name"] == name:
                return k
        return -1

    def field(self, sec, at):
        """A 4-byte image-relative field: (section, offset) of what it names, or ("sym", name) for a symbol no
        section of this object defines, or None for zero with no relocation. Any other value is wrong."""
        s = self.sections[sec]
        raw = u32(s["bytes"], at)
        reloc = s["relocs"].get(at)
        if reloc is None:
            if raw != 0:
                raise Wrong("%s+%#x holds %#x with no relocation where an image-relative address is read" % (s["name"], at, raw))
            return None
        symbol, kind = reloc
        if kind != REL_ADDR32NB:
            raise Wrong("%s+%#x has relocation type %d where ADDR32NB is read" % (s["name"], at, kind))
        sym = self.symbols[symbol]
        if sym["section"] <= 0:
            return ("sym", sym["name"])
        return (sym["section"] - 1, sym["value"] + raw)

    def name_of(self, target):
        if target is None:
            return None
        if target[0] == "sym":
            return target[1]
        best = None
        for sym in self.symbols.values():
            if sym["section"] - 1 == target[0] and sym["value"] == target[1] and sym["name"] and not sym["name"].startswith("."):
                if best is None or (sym["type"] == 0x20 and best["type"] != 0x20):
                    best = sym
        return best["name"] if best else "%s+%#x" % (self.sections[target[0]]["name"], target[1])


def unwind_info(coff, target):
    sec, at = target
    b = coff.sections[sec]["bytes"]
    version, flags = b[at] & 7, b[at] >> 3
    prolog, count = b[at + 1], b[at + 2]
    codes = []
    k = 0
    while k < count:
        offset, op, info = b[at + 4 + 2 * k], b[at + 5 + 2 * k] & 15, b[at + 5 + 2 * k] >> 4
        slots = 1
        value = None
        if op == 1:
            slots = 2 if info == 0 else 3
            value = u16(b, at + 6 + 2 * k) * 8 if info == 0 else u32(b, at + 6 + 2 * k)
        elif op == 2:
            value = info * 8 + 8
        elif op in (4, 8):
            slots = 2
        elif op in (5, 9):
            slots = 3
        codes.append((offset, op, info, value))
        k += slots
    tail = at + 4 + 2 * ((count + 1) & ~1)
    handler = coff.field(sec, tail) if flags & 3 else None
    data = coff.field(sec, tail + 4) if flags & 3 else None
    return {"version": version, "flags": flags, "prolog": prolog, "codes": codes, "handler": handler, "data": data}


def rows_of(coff):
    pdata = coff.section(".pdata")
    if pdata < 0:
        return []
    rows = []
    for at in range(0, len(coff.sections[pdata]["bytes"]), 12):
        start, end, info = coff.field(pdata, at), coff.field(pdata, at + 4), coff.field(pdata, at + 8)
        rows.append((start, end, unwind_info(coff, info)))
    return rows


def tables(coff, native):
    """Each function with a handler: its name and its normalised tables."""
    groups = {}
    for start, end, info in rows_of(coff):
        if not info["flags"] & 3:
            continue
        if native and (info["flags"] & 3) != 3:
            raise Wrong("a row at %s states flags %d: a function with funclets states EHANDLER and UHANDLER" % (coff.name_of(start), info["flags"]))
        if coff.name_of(info["handler"]) != "__CxxFrameHandler3":
            raise Wrong("a row at %s names the handler %s" % (coff.name_of(start), coff.name_of(info["handler"])))
        groups.setdefault(info["data"], []).append((start, end, info))
    result = {}
    for data, rows in groups.items():
        rows.sort(key=lambda r: (r[0][0], r[0][1]))
        parent = rows[0]
        name = coff.name_of(parent[0][0:2])
        result[name] = read_funcinfo(coff, data, rows, native)
    return result


def read_funcinfo(coff, data, rows, native):
    sec, at = data
    b = coff.sections[sec]["bytes"]
    name = coff.name_of(rows[0][0])
    if u32(b, at) != MAGIC:
        raise Wrong("%s: the FuncInfo begins %#x, not the magic number %#x" % (name, u32(b, at), MAGIC))
    max_state, ntry, nip = u32(b, at + 4), u32(b, at + 12), u32(b, at + 20)
    unwind_at, try_at, ip_at = coff.field(sec, at + 8), coff.field(sec, at + 16), coff.field(sec, at + 24)
    unwind_help = s32(b, at + 28)
    starts = {(r[0][0], r[0][1]): r for r in rows}
    funclet_starts = set(list(starts.keys())[1:])
    unwind = []
    for k in range(max_state):
        to = s32(coff.sections[unwind_at[0]]["bytes"], unwind_at[1] + 8 * k)
        action = coff.field(unwind_at[0], unwind_at[1] + 8 * k + 4)
        if action is not None and native and (action[0], action[1]) not in funclet_starts:
            raise Wrong("%s: state %d's cleanup is at no funclet of the function" % (name, k))
        if not -1 <= to < k:
            raise Wrong("%s: state %d unwinds to state %d" % (name, k, to))
        unwind.append((to, action is not None))
    tries = []
    handler_rows = []
    for k in range(ntry):
        tb = coff.sections[try_at[0]]["bytes"]
        o = try_at[1] + 20 * k
        low, high, catch_high, ncatch = s32(tb, o), s32(tb, o + 4), s32(tb, o + 8), s32(tb, o + 12)
        harr = coff.field(try_at[0], o + 16)
        if not 0 <= low <= high < catch_high < max_state:
            raise Wrong("%s: try %d states %d..%d with handlers up to %d of %d states" % (name, k, low, high, catch_high, max_state))
        handlers = []
        for h in range(ncatch):
            hb = coff.sections[harr[0]]["bytes"]
            ho = harr[1] + 20 * h
            adjectives = u32(hb, ho)
            td = coff.name_of(coff.field(harr[0], ho + 4))
            catch_obj = s32(hb, ho + 8)
            funclet = coff.field(harr[0], ho + 12)
            parent_offset = s32(hb, ho + 16)
            if native and (funclet[0], funclet[1]) not in funclet_starts:
                raise Wrong("%s: handler %d of try %d is at no funclet of the function" % (name, h, k))
            handlers.append((adjectives, td, catch_obj != 0))
            handler_rows.append((funclet, parent_offset, high + 1, catch_high, catch_obj))
        tries.append((low, high, catch_high, handlers))
    ips = []
    for k in range(nip):
        ib = coff.sections[ip_at[0]]["bytes"]
        ips.append((coff.field(ip_at[0], ip_at[1] + 8 * k), s32(ib, ip_at[1] + 8 * k + 4)))
    if native:
        check_native(coff, name, rows, ips, handler_rows, unwind_help, max_state)
    return {"max_state": max_state, "unwind": unwind, "tries": tries, "ip_states": sorted(set(s for _, s in ips))}


def lea_rbp(text, at, base_rm):
    """The displacement of `lea rbp, [base + disp]` at `at` (base rsp: rm 4 with a SIB; rdx: rm 2), or None."""
    if text[at] != 0x48 or text[at + 1] != 0x8D:
        return None
    modrm = text[at + 2]
    mod, reg, rm = modrm >> 6, (modrm >> 3) & 7, modrm & 7
    if reg != 5 or rm != base_rm:
        return None
    o = at + 3 + (1 if rm == 4 else 0)
    if mod == 0:
        return 0
    if mod == 1:
        return struct.unpack_from("<b", text, o)[0]
    if mod == 2:
        return s32(text, o)
    return None


def check_native(coff, name, rows, ips, handler_rows, unwind_help, max_state):
    parent = rows[0]
    text_sec, fstart = parent[0]
    text = coff.sections[text_sec]["bytes"]
    if not ips or ips[0][0] != (text_sec, fstart) or ips[0][1] != -1:
        raise Wrong("%s: the IP-to-state map does not begin at the function's first byte at state -1" % name)
    last = -1
    for target, state in ips:
        if target[0] != text_sec or target[1] < last:
            raise Wrong("%s: the IP-to-state map does not rise through the function" % name)
        if not -1 <= state < max_state:
            raise Wrong("%s: the IP-to-state map names state %d of %d" % (name, state, max_state))
        last = target[1]
    # The function's own rbp, from its prologue: the lea after the allocation.
    p = fstart
    base = None
    while p < fstart + parent[2]["prolog"] + 16:
        base = lea_rbp(text, p, 4)
        if base is not None:
            break
        p += 1
    if base is None:
        raise Wrong("%s: no `lea rbp, [rsp + n]` in the prologue" % name)
    help_at = p + (5 if text[p + 2] >> 6 == 1 else 8)
    if text[help_at:help_at + 7] != bytes([0x49, 0xC7, 0xC3, 0xFE, 0xFF, 0xFF, 0xFF]):
        while help_at < fstart + 256 and text[help_at:help_at + 4] in (bytes([0x0F, 0x29, 0x74, 0x24]),):
            help_at += 6
    if text[help_at:help_at + 7] != bytes([0x49, 0xC7, 0xC3, 0xFE, 0xFF, 0xFF, 0xFF]):
        found = text.find(bytes([0x49, 0xC7, 0xC3, 0xFE, 0xFF, 0xFF, 0xFF]), fstart, fstart + 256)
        if found < 0:
            raise Wrong("%s: the body does not set UnwindHelp to -2 (mov r11, -2)" % name)
        help_at = found
    store = help_at + 7
    if text[store:store + 3] == bytes([0x4C, 0x89, 0x5C]) and text[store + 3] == 0x24:
        slot = struct.unpack_from("<b", text, store + 4)[0]
    elif text[store:store + 3] == bytes([0x4C, 0x89, 0x9C]) and text[store + 3] == 0x24:
        slot = s32(text, store + 4)
    else:
        raise Wrong("%s: -2 is not stored to [rsp + n] after it is made" % name)
    if slot != unwind_help:
        raise Wrong("%s: the body sets [rsp + %d] to -2, and UnwindHelp is %d" % (name, slot, unwind_help))
    starts = {(r[0][0], r[0][1]): r for r in rows}
    for funclet, parent_offset, catch_low, catch_high, catch_obj in handler_rows:
        row = starts[(funclet[0], funclet[1])]
        at = funclet[1]
        if text[at:at + 5] != bytes([0x48, 0x89, 0x54, 0x24, 0x10]):
            raise Wrong("%s: a catch funclet does not begin `mov [rsp + 16], rdx`" % name)
        pushes = sum(1 for c in row[2]["codes"] if c[1] == 0)
        alloc = sum(c[3] for c in row[2]["codes"] if c[1] in (1, 2))
        if pushes < 1 or row[2]["codes"][-1][1] != 0 or row[2]["codes"][-1][2] != 5:
            raise Wrong("%s: a catch funclet's first unwind code is not the push of rbp" % name)
        if parent_offset != 16 + 8 * pushes + alloc:
            raise Wrong("%s: a handler's ParentFrameOffset is %d, and its funclet stores rdx %d bytes above its rsp" % (name, parent_offset, 16 + 8 * pushes + alloc))
        q = at + 5
        disp = None
        while q < at + row[2]["prolog"] + 8:
            disp = lea_rbp(text, q, 2)
            if disp is not None:
                break
            q += 1
        if disp != base:
            raise Wrong("%s: a catch funclet makes rbp rdx + %s, and the function's rbp is rsp + %d" % (name, disp, base))
        if not any(t == funclet and catch_low <= s <= catch_high for t, s in ips):
            raise Wrong("%s: a catch funclet has no IP-to-state row at its first byte with a state of its try's handlers" % name)


def main():
    args = sys.argv[1:]
    twin = None
    dump = False
    if "--twin" in args:
        k = args.index("--twin")
        twin = args[k + 1]
        del args[k:k + 2]
    if "--dump" in args:
        args.remove("--dump")
        dump = True
    if len(args) != 1:
        print(__doc__)
        return 2
    try:
        mine = tables(Coff(args[0]), True)
        if dump:
            for name in sorted(mine):
                print(name, mine[name])
        if not mine:
            raise Wrong("no function of %s names a handler" % args[0])
        if twin:
            theirs = tables(Coff(twin), False)
            if dump:
                for name in sorted(theirs):
                    print("twin", name, theirs[name])
            for name in sorted(mine):
                if name not in theirs:
                    raise Wrong("%s has exception tables here and none in clang's object" % name)
                if mine[name] != theirs[name]:
                    raise Wrong("%s: the tables differ from clang's:\n  native %s\n  clang  %s" % (name, mine[name], theirs[name]))
            for name in sorted(theirs):
                if name not in mine:
                    raise Wrong("%s has exception tables in clang's object and none here" % name)
    except Wrong as e:
        print("decisive: %s" % e)
        return 1
    except (OSError, IndexError, struct.error, KeyError, TypeError) as e:
        print("unreadable: %s" % e)
        return 2
    states = sum(t["max_state"] for t in mine.values())
    print("%d functions with exception tables, %d states%s" % (len(mine), states, ", equal to clang's" if twin else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
