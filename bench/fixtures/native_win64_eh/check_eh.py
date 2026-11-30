#!/usr/bin/env python3
"""The C++ exception tables of a COFF object for x86_64 Windows, read back and held to what the native backend
states (src/compiler/native/AMD64.md, "Exception funclets"), and to clang's tables for the same IR.

    python3 check_eh.py OBJECT [--ir IR] [--layout LAYOUT] [--twin CLANG_OBJECT] [--dump]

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
  * each funclet's prologue, catch or cleanup, decoded from .text: `mov [rsp + 16], rdx`, `push rbp`, its pushes
    and its allocation as its unwind codes state them, and `lea rbp, [rdx + n]` with the n of the function's own
    `lea rbp, [rsp + n]`; and a catch funclet's ParentFrameOffset is where the first instruction stored rdx, above
    the funclet's rsp after the prologue: 16 + 8 * pushes + allocation;
  * UnwindHelp is a slot the function's body sets to -2 (`mov r11, -2; mov [rsp + UnwindHelp], r11`) before
    anything else;
  * each funclet's code, decoded from .text (the forms the backend writes; any other is unreadable): every
    callee-saved register it writes, general or xmm, has its unwind code, a push or a save;
  * in a catch funclet, each `lea rax, [rip + continuation]` (a catchret's) is followed by the epilogue the unwinder
    recognises, held to the funclet's unwind codes: an xmm restore from each save's slot, `add rsp` by the
    allocation, a pop of each pushed register in the reverse order of the pushes, `pop rbp` last, and `ret`;
  * a handler's catch object is a slot the handler reads: its funclet through rbp, or a continuation of its
    catchrets through rsp before that continuation's first jump or return.

With --ir (the module OBJECT was compiled from), every function of the IR in which an invoke the entry reaches
unwinds to a catchswitch or a cleanuppad has exception tables, each try lists the handlers of one catchswitch of its
function, in the catchswitch's order, and a typed handler whose catchpad names a catch object is not at
displacement 0, which the C++ runtime reads as none. With --ir and --layout (`native_cg layout IR`: each block's
first byte from its function's), each catch funclet's `lea rax, [rip + continuation]` is the first byte of a block
that a catchret of its function continues at. With --twin, each such function of OBJECT must have the same
normalised tables in CLANG_OBJECT. A failure prints `decisive: ` and the first thing that is wrong (every misplaced
continuation at once, catch-all handlers first), and exits 1; an unreadable file or instruction exits 2; success
prints one line.
"""
import re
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
        elif op == 8:
            slots = 2
            value = u16(b, at + 6 + 2 * k) * 16
        elif op == 4:
            slots = 2
        elif op == 9:
            slots = 3
            value = u32(b, at + 6 + 2 * k)
        elif op == 5:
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
            handler_rows.append((funclet, parent_offset, high + 1, catch_high, catch_obj, td is None))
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


class Unreadable(Exception):
    pass


# Win64's callee-saved registers: rbx, rbp, rsi, rdi, r12..r15, and xmm6..xmm15.
CALLEE_GPRS = {3, 5, 6, 7, 12, 13, 14, 15}
CALLEE_XMMS = set(range(6, 16))
GPR_NAMES = ["rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi"] + ["r%d" % k for k in range(8, 16)]
# Two-byte opcodes (0F xx) whose ModRM.reg names an xmm register, and those of them that write no xmm register
# there: stores (the r/m operand is written), compares, and conversions or extractions to a general register.
SSE_OPS = set(range(0x10, 0x18)) | set(range(0x28, 0x30)) | set(range(0x50, 0x80)) | set(range(0xC2, 0xC7)) | set(range(0xD0, 0x100))
SSE_STORES = {0x11, 0x13, 0x17, 0x29, 0x2B, 0x7F, 0xD6}
SSE_TO_GPR = {0x2C, 0x2D, 0x50, 0xC5, 0xD7}


def decode(text, at):
    """One instruction at `at`, of the forms the native backend writes: its length, opcode map (1, 0x0F, 0x38 or
    0x3A) and opcode, mandatory prefix, REX.W, ModRM fields with REX applied (`rm` None for a memory operand), the
    memory operand's base (`rip` for rip-relative) and displacement, and the general and xmm registers it writes.
    Anything else is Unreadable: this reads the backend's code, not every x86 instruction."""
    p = at
    prefix = None
    while text[p] in (0x66, 0xF2, 0xF3, 0xF0, 0x2E, 0x3E, 0x26, 0x36, 0x64, 0x65):
        if text[p] in (0x66, 0xF2, 0xF3):
            prefix = text[p]
        p += 1
    rex = 0
    if 0x40 <= text[p] <= 0x4F:
        rex = text[p]
        p += 1
    w, r_ext, x_ext, b_ext = rex >> 3 & 1, (rex >> 2 & 1) << 3, rex >> 1 & 1, (rex & 1) << 3
    op = text[p]
    p += 1
    omap = 1
    if op == 0x0F:
        omap = 0x0F
        op = text[p]
        p += 1
        if op in (0x38, 0x3A):
            omap = op
            op = text[p]
            p += 1
    ins = {"at": at, "map": omap, "op": op, "prefix": prefix, "w": w, "reg": None, "rm": None, "base": None,
           "disp": None, "gpr": set(), "xmm": set()}
    imm16_32 = 2 if prefix == 0x66 else 4
    has_modrm = False
    imm = 0
    if omap == 1:
        if op < 0x40 and op & 7 < 4:
            has_modrm = True
        elif op < 0x40 and op & 7 == 4:
            imm = 1
        elif op < 0x40 and op & 7 == 5:
            imm = imm16_32
        elif 0x50 <= op <= 0x57:
            pass
        elif 0x58 <= op <= 0x5F:
            ins["gpr"].add((op & 7) + b_ext)
        elif op in (0x63, 0x69, 0x6B, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8A, 0x8B, 0x8D, 0x8F, 0xC0, 0xC1, 0xC6,
                    0xC7, 0xD0, 0xD1, 0xD2, 0xD3, 0xF6, 0xF7, 0xFE, 0xFF, 0x80, 0x81, 0x83):
            has_modrm = True
            imm = {0x69: imm16_32, 0x6B: 1, 0x80: 1, 0x81: imm16_32, 0x83: 1, 0xC0: 1, 0xC1: 1, 0xC6: 1, 0xC7: imm16_32}.get(op, 0)
        elif op == 0x68:
            imm = 4
        elif op == 0x6A or 0x70 <= op <= 0x7F or op == 0xEB or op == 0xA8:
            imm = 1
        elif 0x90 <= op <= 0x97:
            if op != 0x90 or b_ext:
                ins["gpr"] |= {0, (op & 7) + b_ext}
        elif op in (0x98, 0x99):
            ins["gpr"].add(0 if op == 0x98 else 2)
        elif op == 0xA9:
            imm = imm16_32
        elif 0xB0 <= op <= 0xB7:
            imm = 1
            ins["gpr"].add((op & 7) + b_ext)
        elif 0xB8 <= op <= 0xBF:
            imm = 8 if w else imm16_32
            ins["gpr"].add((op & 7) + b_ext)
        elif op in (0xE8, 0xE9):
            imm = 4
        elif op == 0xC2:
            imm = 2
        elif op in (0xC3, 0xCC, 0xC9, 0xF4, 0x9C, 0x9D):
            pass
        else:
            raise Unreadable("opcode %#x at %#x" % (op, at))
    elif omap == 0x0F:
        if op in (0x05, 0x0B, 0x31, 0xA2):
            ins["gpr"] |= {0x31: {0, 2}, 0xA2: {0, 1, 2, 3}}.get(op, set())
        elif 0x80 <= op <= 0x8F:
            imm = 4
        elif 0xC8 <= op <= 0xCF:
            ins["gpr"].add((op & 7) + b_ext)
        else:
            has_modrm = True
            if op in (0x70, 0x71, 0x72, 0x73, 0xA4, 0xAC, 0xBA, 0xC2, 0xC4, 0xC5, 0xC6):
                imm = 1
    else:
        has_modrm = True
        imm = 1 if omap == 0x3A else 0
    mod = None
    if has_modrm:
        modrm = text[p]
        p += 1
        mod, reg, rm = modrm >> 6, (modrm >> 3 & 7) + r_ext, modrm & 7
        ins["reg"] = reg
        if mod == 3:
            ins["rm"] = rm + b_ext
        else:
            base = rm + b_ext
            if rm == 4:
                sib = text[p]
                p += 1
                base = (sib & 7) + b_ext
                if sib & 7 == 5 and mod == 0:
                    base = None
            if mod == 0 and rm == 5:
                base = "rip"
            ins["base"] = base
            if mod == 1:
                ins["disp"] = struct.unpack_from("<b", text, p)[0]
                p += 1
            elif mod == 2 or (mod == 0 and (rm == 5 or base is None)):
                ins["disp"] = s32(text, p)
                p += 4
            else:
                ins["disp"] = 0
        if omap == 1 and op in (0xF6, 0xF7) and reg & 7 < 2:
            imm = 1 if op == 0xF6 else imm16_32
    p += imm
    ins["length"] = p - at
    ins["writes"] = writes_of(ins, mod)
    return ins


def writes_of(ins, mod):
    """The general registers and the xmm registers an instruction decoded by `decode` writes: {"gpr", "xmm"}."""
    gpr, xmm = set(ins["gpr"]), set()
    op, omap, reg, rm = ins["op"], ins["map"], ins["reg"], ins["rm"]
    sse = omap in (0x38, 0x3A) or (omap == 0x0F and op in SSE_OPS)
    if sse:
        if omap == 0x3A and op in (0x14, 0x16, 0x17):
            if rm is not None:
                gpr.add(rm)
        elif omap == 0x0F and op == 0x7E and ins["prefix"] == 0x66:
            if rm is not None:
                gpr.add(rm)
        elif omap == 0x0F and op in SSE_STORES:
            if rm is not None:
                xmm.add(rm)
        elif omap == 0x0F and op in SSE_TO_GPR:
            gpr.add(reg)
        elif omap == 0x0F and op in (0x2E, 0x2F):
            pass
        else:
            xmm.add(reg)
        return {"gpr": gpr, "xmm": xmm}
    if omap == 0x0F:
        if 0x40 <= op <= 0x4F or op in (0xAF, 0xB6, 0xB7, 0xBE, 0xBF, 0xBC, 0xBD, 0xB8):
            gpr.add(reg)
        elif 0x90 <= op <= 0x9F or op in (0xA4, 0xA5, 0xAC, 0xAD):
            if rm is not None:
                gpr.add(rm)
        elif op in (0xB0, 0xB1, 0xC0, 0xC1):
            gpr.add(0 if op in (0xB0, 0xB1) else reg)
            if rm is not None:
                gpr.add(rm)
        elif op == 0x01 and rm is not None:
            gpr |= {0, 2}
        return {"gpr": gpr, "xmm": xmm}
    if omap != 1 or reg is None:
        return {"gpr": gpr, "xmm": xmm}
    if op < 0x40:
        if op & 7 in (0, 1) and op & 0x38 != 0x38:
            if rm is not None:
                gpr.add(rm)
        elif op & 7 in (2, 3) and op & 0x38 != 0x38:
            gpr.add(reg)
    elif op in (0x63, 0x69, 0x6B, 0x8A, 0x8B, 0x8D):
        gpr.add(reg)
    elif op in (0x86, 0x87):
        gpr.add(reg)
        if rm is not None:
            gpr.add(rm)
    elif op in (0x88, 0x89, 0x8F, 0xC6, 0xC7, 0xC0, 0xC1, 0xD0, 0xD1, 0xD2, 0xD3):
        if rm is not None:
            gpr.add(rm)
    elif op in (0x80, 0x81, 0x83):
        if reg & 7 != 7 and rm is not None:
            gpr.add(rm)
    elif op in (0xF6, 0xF7):
        if reg & 7 in (2, 3) and rm is not None:
            gpr.add(rm)
        elif reg & 7 >= 4:
            gpr |= {0, 2}
    elif op in (0xFE, 0xFF):
        if reg & 7 < 2 and rm is not None:
            gpr.add(rm)
    return {"gpr": gpr, "xmm": xmm}


def instructions(text, start, end):
    """The instructions from `start` to `end`, decoded in order."""
    acc = []
    p = start
    while p < end:
        ins = decode(text, p)
        acc.append(ins)
        p += ins["length"]
    if p != end:
        raise Unreadable("an instruction runs past %#x" % end)
    return acc


def is_jump(ins):
    """An instruction that leaves the straight line: ret, jmp, an indirect jump, or ud2."""
    if ins["map"] == 1:
        return ins["op"] in (0xC3, 0xC2, 0xE9, 0xEB) or (ins["op"] == 0xFF and ins["reg"] & 7 in (4, 5))
    return ins["map"] == 0x0F and ins["op"] == 0x0B


def reads_slot(ins, base, disp):
    """Whether an instruction reads the frame slot at [base + disp], or takes its address: any memory operand
    there but a plain store's."""
    if ins["base"] != base or ins["disp"] != disp:
        return False
    if ins["map"] == 1 and ins["op"] in (0x88, 0x89, 0xC6, 0xC7, 0x8F):
        return False
    if ins["map"] == 0x0F and (ins["op"] in SSE_STORES or (ins["op"] == 0x7E and ins["prefix"] == 0x66) or 0x90 <= ins["op"] <= 0x9F):
        return False
    return True


def lea_rax_rip(ins, relocs):
    """The target of `lea rax, [rip + n]` with no relocation, a block of the function (a catchret's continuation),
    or None."""
    if ins["map"] == 1 and ins["op"] == 0x8D and ins["w"] and ins["reg"] == 0 and ins["base"] == "rip" and ins["at"] + ins["length"] - 4 not in relocs:
        return ins["at"] + ins["length"] + ins["disp"]
    return None


def ir_catchswitches(path):
    """Per function of an IR text file: each catchswitch's handlers in its order, each as (adjectives, type
    descriptor or None, whether it names a catch object), as the tables normalise a handler."""
    result = {}
    name, label, pads, switches = None, None, {}, []
    for line in open(path, encoding="utf-8"):
        m = re.match(r'define\b[^@]*@"?([^"(]+)"?\(', line)
        if m:
            name, label, pads, switches = m.group(1), "entry", {}, []
            continue
        if name is None:
            continue
        if line.startswith("}"):
            result[name] = [[pads[h] for h in labels] for labels in switches]
            name = None
            continue
        m = re.match(r"([A-Za-z0-9_.]+):", line)
        if m:
            label = m.group(1)
            continue
        m = re.search(r"= catchswitch within \S+ \[([^\]]*)\]", line)
        if m:
            switches.append(re.findall(r"label %([A-Za-z0-9_.]+)", m.group(1)))
            continue
        m = re.search(r'= catchpad within \S+ \[ptr (null|@"?(?:\\x01)?([^"\],]+)"?), i32 (-?\d+), ptr (null|%\S+)\]', line)
        if m:
            pads[label] = (int(m.group(3)), m.group(2), m.group(4) != "null")
    return result

# The .text being read (check_native sets it), and what --ir and --layout give check_native: per function, its
# blocks' offsets and the blocks its catchrets continue at; and the misplaced continuations it finds.
TEXT = [b""]
CONTEXT = {"layout": {}, "conts": {}, "misplaced": []}


def ir_funclet_functions(path):
    """Per function of an IR text file: whether an invoke the entry reaches unwinds to a catchswitch or a cleanuppad
    (a pad is the first instruction of its block that is not a phi), and the blocks its catchrets continue at. The
    entry reaches a block through the labels of its terminators: br, switch, invoke, catchswitch, catchret and
    cleanupret."""
    result = {}
    name = None
    for line in open(path, encoding="utf-8"):
        m = re.match(r'define\b[^@]*@"?([^"(]+)"?\(', line)
        if m:
            name, label, order, first, edges, unwinds, conts = m.group(1), "entry", ["entry"], {}, {}, [], set()
            continue
        if name is None:
            continue
        if line.startswith("}"):
            seen, work = set(), [order[0]]
            while work:
                b = work.pop()
                if b not in seen:
                    seen.add(b)
                    work.extend(edges.get(b, []))
            needs = any(b in seen and first.get(to) in ("catchswitch", "cleanuppad") for b, to in unwinds)
            result[name] = {"needs": needs, "conts": conts}
            name = None
            continue
        m = re.match(r"([A-Za-z0-9_.]+):", line)
        if m:
            label = m.group(1)
            if label not in order:
                order.append(label)
            continue
        body = line.split(";", 1)[0].strip()
        if not body:
            continue
        op = re.match(r"(?:%\S+ = )?(\w+)", body).group(1)
        if op != "phi" and label not in first:
            first[label] = op
        if op in ("br", "switch", "invoke", "catchswitch", "catchret", "cleanupret"):
            edges.setdefault(label, []).extend(re.findall(r"label %([A-Za-z0-9_.]+)", body))
        if op == "invoke":
            u = re.search(r"unwind label %([A-Za-z0-9_.]+)", body)
            if u:
                unwinds.append((label, u.group(1)))
        if op == "catchret":
            conts.update(re.findall(r"to label %([A-Za-z0-9_.]+)", body))
    return result


def read_layout(path):
    """`native_cg layout`'s lines, NAME<TAB>BLOCK<TAB>OFFSET: per function, each block's first byte."""
    result = {}
    for line in open(path, encoding="utf-8"):
        parts = line.rstrip("\r\n").split("\t")
        if len(parts) == 3:
            result.setdefault(parts[0], {})[parts[1]] = int(parts[2])
    return result


def check_ir_handlers(mine, ir):
    """Each try of the native tables lists the handlers of a catchswitch of its function in the IR, in that
    catchswitch's order: the first that matches takes the exception, so the order is what a program sees. A typed
    handler whose catchpad names a catch object is not at displacement 0, which the C++ runtime reads as none (a
    typed handler with no object, `catch (int)`, is at 0)."""
    for name in sorted(mine):
        left = list(ir.get(name, []))
        for k, t in enumerate(mine[name]["tries"]):
            shape = [h[:2] for h in t[3]]
            same = [s for s in left if [h[:2] for h in s] == shape]
            if not same:
                raise Wrong("%s: try %d lists the handlers %s, and no catchswitch of the function in the IR lists those, in that order (the IR's: %s)" % (name, k, t[3], ir.get(name, [])))
            if t[3] not in same:
                for j, (native, want) in enumerate(zip(t[3], same[0])):
                    if want[2] and not native[2] and native[1] is not None:
                        raise Wrong("%s: handler %d of try %d, of the type %s, has its catch object at displacement 0, which the C++ runtime reads as none; its catchpad names one" % (name, j, k, native[1]))
                raise Wrong("%s: try %d lists the handlers %s, and the IR's catchswitch %s" % (name, k, t[3], same[0]))
            left.remove(t[3])


def check_catchret_epilogue(name, code, k, row):
    """After the continuation's lea at code[k]: the epilogue the unwinder recognises, held to the funclet's unwind
    codes: `movaps xmm, [rsp + n]` for each save, `add rsp` by the allocation, the pops in the reverse order of the
    pushes (the codes' order, rbp last), and `ret`."""
    lea = code[k]
    codes = row[2]["codes"]
    saves = sorted((c[2], c[3]) for c in codes if c[1] in (8, 9))
    alloc = sum(c[3] for c in codes if c[1] in (1, 2))
    pushes = [c[2] for c in codes if c[1] == 0]
    k += 1
    restores = []
    while k < len(code) and code[k]["map"] == 0x0F and code[k]["op"] == 0x28 and code[k]["base"] == 4:
        restores.append((code[k]["reg"], code[k]["disp"]))
        k += 1
    ok = k < len(code) and code[k]["map"] == 1 and code[k]["op"] in (0x81, 0x83) and code[k]["reg"] == 0 and code[k]["rm"] == 4 and code[k]["w"]
    freed = None
    if ok:
        end = code[k]["at"] + code[k]["length"]
        freed = struct.unpack_from("<b", TEXT[0], end - 1)[0] if code[k]["op"] == 0x83 else s32(TEXT[0], end - 4)
    k += 1
    pops = []
    while ok and k < len(code) and code[k]["map"] == 1 and 0x58 <= code[k]["op"] <= 0x5F:
        pops.append(min(code[k]["gpr"]))
        k += 1
    ok = ok and k < len(code) and code[k]["map"] == 1 and code[k]["op"] == 0xC3 and pops and pops[-1] == 5
    if not ok:
        raise Wrong("%s: a catch funclet's `lea rax, [rip + continuation]` at %#x is not followed by its epilogue, `add rsp`, the pops, `pop rbp` and `ret`" % (name, lea["at"]))
    if sorted(restores) != saves:
        raise Wrong("%s: a catch funclet's epilogue after %#x restores %s, and its unwind codes save %s (xmm, [rsp + n])" % (name, lea["at"], sorted(restores), saves))
    if freed != alloc:
        raise Wrong("%s: a catch funclet's epilogue after %#x frees %d bytes, and its unwind codes allocate %d" % (name, lea["at"], freed, alloc))
    if pops != pushes:
        raise Wrong("%s: a catch funclet's epilogue after %#x pops %s, and its unwind codes push %s (last first)" % (name, lea["at"], [GPR_NAMES[r] for r in pops], [GPR_NAMES[r] for r in pushes]))


def check_funclet_saves(name, row, code):
    """Each callee-saved register a funclet writes has its unwind code: a push for a general register, a save for an
    xmm one. The funclet's own prologue and epilogue write rbp and what they pop."""
    pushed = {c[2] for c in row[2]["codes"] if c[1] == 0}
    saved = {c[2] for c in row[2]["codes"] if c[1] in (8, 9)}
    for ins in code:
        for r in sorted(ins["writes"]["gpr"] & CALLEE_GPRS):
            if r not in pushed:
                raise Wrong("%s: a funclet writes %s at %#x, and its unwind codes push no %s" % (name, GPR_NAMES[r], ins["at"], GPR_NAMES[r]))
        for x in sorted(ins["writes"]["xmm"] & CALLEE_XMMS):
            if x not in saved:
                raise Wrong("%s: a funclet writes xmm%d at %#x, and its unwind codes save no xmm%d" % (name, x, ins["at"], x))


def slot_read(text, code, conts, parent_end, base, catch_obj):
    """Whether the catch object's slot is read where the handler takes the exception: by its funclet, through rbp
    (`rbp + offset - n`, n the function's `lea rbp, [rsp + n]`), or by a continuation of its catchrets, through rsp,
    before the continuation leaves its straight line."""
    if any(reads_slot(ins, 5, catch_obj - base) for ins in code):
        return True
    for cont in conts:
        p = cont
        while p < parent_end:
            ins = decode(text, p)
            if reads_slot(ins, 4, catch_obj):
                return True
            if is_jump(ins):
                break
            p += ins["length"]
    return False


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
    code_of = {}
    TEXT[0] = text
    for row in rows[1:]:
        if row[0][0] != text_sec or row[1][0] != text_sec:
            raise Wrong("%s: a funclet's row is not in the function's section" % name)
        code_of[row[0][1]] = instructions(text, row[0][1], row[1][1])
        check_funclet_saves(name, row, code_of[row[0][1]])
    # Every funclet's prologue, a catch funclet's or a cleanup's: the parent's rbp, made from the rdx it passes.
    catch_starts = {(h[0][0], h[0][1]) for h in handler_rows}
    for key, row in starts.items():
        if row is parent:
            continue
        kind = "catch" if key in catch_starts else "cleanup"
        at = key[1]
        if text[at:at + 5] != bytes([0x48, 0x89, 0x54, 0x24, 0x10]):
            raise Wrong("%s: a %s funclet does not begin `mov [rsp + 16], rdx`" % (name, kind))
        if not row[2]["codes"] or row[2]["codes"][-1][1] != 0 or row[2]["codes"][-1][2] != 5:
            raise Wrong("%s: a %s funclet's first unwind code is not the push of rbp" % (name, kind))
        q = at + 5
        disp = None
        while q < at + row[2]["prolog"] + 8:
            disp = lea_rbp(text, q, 2)
            if disp is not None:
                break
            q += 1
        if disp != base:
            raise Wrong("%s: a %s funclet makes rbp rdx + %s, and the function's rbp is rsp + %d" % (name, kind, disp, base))
    layout = CONTEXT["layout"].get(name)
    if layout is None and CONTEXT["layout"]:
        raise Wrong("%s: the layout lists no block of the function" % name)
    allowed = None
    if layout is not None:
        allowed = {fstart + layout[label]: label for label in CONTEXT["conts"].get(name, set()) if label in layout}
    for funclet, parent_offset, catch_low, catch_high, catch_obj, catch_all in handler_rows:
        row = starts[(funclet[0], funclet[1])]
        at = funclet[1]
        pushes = sum(1 for c in row[2]["codes"] if c[1] == 0)
        alloc = sum(c[3] for c in row[2]["codes"] if c[1] in (1, 2))
        if parent_offset != 16 + 8 * pushes + alloc:
            raise Wrong("%s: a handler's ParentFrameOffset is %d, and its funclet stores rdx %d bytes above its rsp" % (name, parent_offset, 16 + 8 * pushes + alloc))
        if not any(t == funclet and catch_low <= s <= catch_high for t, s in ips):
            raise Wrong("%s: a catch funclet has no IP-to-state row at its first byte with a state of its try's handlers" % name)
        code = code_of[at]
        conts = []
        misplaced = False
        for k, ins in enumerate(code):
            cont = lea_rax_rip(ins, coff.sections[text_sec]["relocs"])
            if cont is not None:
                check_catchret_epilogue(name, code, k, row)
                conts.append(cont)
                if allowed is not None and cont not in allowed:
                    misplaced = True
                    CONTEXT["misplaced"].append((not catch_all, "%s: the %s handler's funclet resumes the function at +%#x, and no catchret continuation of it begins there (they begin at %s)" % (
                        name, "catch-all" if catch_all else "typed", cont - fstart, ", ".join("%%%s +%#x" % (l, a - fstart) for a, l in sorted(allowed.items())))))
        # A continuation that is not one reads nothing of the handler's: the misplacement is the finding.
        if not misplaced and catch_obj != 0 and not slot_read(text, code, conts, parent[1][1], base, catch_obj):
            raise Wrong("%s: a handler's catch object is [rsp + %d], and neither its funclet nor a continuation of its catchrets reads that slot" % (name, catch_obj))


def main():
    args = sys.argv[1:]
    twin = None
    ir = None
    dump = False
    if "--twin" in args:
        k = args.index("--twin")
        twin = args[k + 1]
        del args[k:k + 2]
    if "--ir" in args:
        k = args.index("--ir")
        ir = args[k + 1]
        del args[k:k + 2]
    layout = None
    if "--layout" in args:
        k = args.index("--layout")
        layout = args[k + 1]
        del args[k:k + 2]
    if "--dump" in args:
        args.remove("--dump")
        dump = True
    if len(args) != 1:
        print(__doc__)
        return 2
    try:
        funclet_fns = ir_funclet_functions(ir) if ir else {}
        if layout:
            if not ir:
                raise Wrong("--layout reads the catchret continuations of --ir")
            CONTEXT["layout"] = read_layout(layout)
            CONTEXT["conts"] = {n: f["conts"] for n, f in funclet_fns.items()}
        mine = tables(Coff(args[0]), True)
        if dump:
            for name in sorted(mine):
                print(name, mine[name])
        if not mine:
            raise Wrong("no function of %s names a handler" % args[0])
        if CONTEXT["misplaced"]:
            found = sorted(CONTEXT["misplaced"], key=lambda m: m[0])
            raise Wrong("%d catchret continuations are not where a block a catchret continues at begins:\n  %s" % (len(found), "\n  ".join(m[1] for m in found)))
        if ir:
            for name in sorted(funclet_fns):
                if funclet_fns[name]["needs"] and name not in mine:
                    raise Wrong("%s: an invoke the entry reaches unwinds to a catchswitch or a cleanuppad in the IR, and the function has no exception tables here" % name)
            check_ir_handlers(mine, ir_catchswitches(ir))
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
    except (OSError, IndexError, struct.error, KeyError, TypeError, Unreadable) as e:
        print("unreadable: %s" % e)
        return 2
    states = sum(t["max_state"] for t in mine.values())
    print("%d functions with exception tables, %d states%s%s" % (len(mine), states, ", handlers as the IR orders them" if ir else "", ", equal to clang's" if twin else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
