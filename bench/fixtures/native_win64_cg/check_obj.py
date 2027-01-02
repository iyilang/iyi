#!/usr/bin/env python3
"""Structural inspection of a COFF object the native backend wrote for x86_64 Windows.

    python3 check_obj.py OBJECT [--naked NAME]... [--tls]

It reads the object with nothing but `struct` and requires what src/compiler/native/amd64/win64.iyi and
src/compiler/native/driver.iyi state about it:

  * the file is an x86_64 COFF object, and every relocation is one of the kinds the code generator emits: REL32
    and SECREL in .text, ADDR64 in data, ADDR32NB in .pdata;
  * the function table: .pdata is rows of three image-relative fields, each with its relocation; a row begins at
    a function's symbol and ends at the function's last byte, which is where the next function's padding or the
    section's end begins;
  * every function has a row, except the ones named with --naked, which have no prologue;
  * the prologue, decoded here from the bytes of .text: `push rbp` (a function that keeps no frame record has neither
    it nor the `lea rbp`, and pushes rbp last where it saves it), a push for each callee-saved general register,
    the allocation (`sub rsp, n`, or for a page or more `mov r11, rax; mov eax, n; call __chkstk; sub rsp, rax;
    mov rax, r11` with the call's relocation naming __chkstk), `lea rbp, [rsp + n + 8 * pushes]`, and a `movaps`
    for each saved xmm register at a 16-byte boundary. The pushes and the allocation together leave rsp on a
    16-byte boundary;
  * the UNWIND_INFO of each row, read from .xdata: version 1, no handler, no frame register, a prologue size that
    is the end of the last instruction above, and exactly one unwind code per push, allocation and xmm save, at
    that instruction's end, with its register and its size or offset, last instruction first;
  * thread-locals: every offset relocation (SECREL) has a read of `_tls_index` beside it, and with --tls there is
    at least one. The instructions from each read of `_tls_index` to the offset it belongs to are decoded: the
    index is read through `lea r, [rip + _tls_index]`, the thread's blocks from `gs:[0x58]`, and between them and
    the offset there is exactly one shift, left by 3: a block's address is 8 bytes, and an executable's index
    is 0, so no run can show another scale.

A failure prints `decisive: ` and the first thing that is wrong, and exits 1. A file that cannot be read as a COFF
object at all exits 2. Success prints one line of counts.
"""
import struct
import sys

REL_ADDR64, REL_ADDR32NB, REL_REL32, REL_SECREL = 1, 3, 4, 11
UWOP_PUSH, UWOP_ALLOC_LARGE, UWOP_ALLOC_SMALL, UWOP_XMM, UWOP_XMM_FAR = 0, 1, 2, 8, 9
PUSH_BYTE = {0x53: 3, 0x55: 5, 0x57: 7, 0x56: 6}  # rbx rbp rdi rsi
REG = ["rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15"]


class Wrong(Exception):
    pass


def u16(b, at):
    return struct.unpack_from("<H", b, at)[0]


def u32(b, at):
    return struct.unpack_from("<I", b, at)[0]


def read(path):
    data = open(path, "rb").read()
    if len(data) < 20 or u16(data, 0) != 0x8664:
        raise Wrong("the file is not an x86_64 COFF object: it begins %s" % data[:2].hex())
    nsec, symoff, nsym = u16(data, 2), u32(data, 8), u32(data, 12)
    strtab = symoff + 18 * nsym

    def name_at(raw):
        if raw[:4] == b"\0\0\0\0":
            start = strtab + u32(raw, 4)
            return data[start:data.index(b"\0", start)].decode()
        return raw.rstrip(b"\0").decode()

    sections = []
    for k in range(nsec):
        at = 20 + 40 * k
        raw = data[at:at + 8]
        name = raw.rstrip(b"\0").decode()
        if name.startswith("/"):
            start = strtab + int(name[1:])
            name = data[start:data.index(b"\0", start)].decode()
        size, ptr, relptr, nrel, chars = u32(data, at + 16), u32(data, at + 20), u32(data, at + 24), u16(data, at + 32), u32(data, at + 36)
        body = data[ptr:ptr + size] if ptr and not chars & 0x80 else b""
        relocs = [(u32(data, relptr + 10 * r), u32(data, relptr + 10 * r + 4), u16(data, relptr + 10 * r + 8)) for r in range(nrel)]
        sections.append({"name": name, "bytes": body, "relocs": relocs, "size": size})
    symbols = {}
    k = 0
    while k < nsym:
        at = symoff + 18 * k
        symbols[k] = {"name": name_at(data[at:at + 8]), "value": u32(data, at + 8), "section": struct.unpack_from("<h", data, at + 12)[0],
                      "type": u16(data, at + 14), "class": data[at + 16]}
        k += 1 + data[at + 17]
    return sections, symbols


def decode_prologue(text, start, end, relocs_at, symbols):
    """The prologue's unwind-relevant instructions: (end offset, op, register or -1, value), and the facts to check."""
    at = start
    events = []

    def byte(k):
        return text[at + k] if at + k < end else -1

    pushes = 0
    while True:
        if byte(0) in PUSH_BYTE:
            reg = PUSH_BYTE[byte(0)]
            at += 1
        elif byte(0) == 0x41 and 0x54 <= byte(1) <= 0x57:
            reg = byte(1) - 0x50 + 8
            at += 2
        else:
            break
        pushes += 1
        events.append((at - start, UWOP_PUSH, reg, 0))
    alloc = 0
    probed = False
    if text[at:at + 3] == b"\x48\x83\xec":
        alloc = text[at + 3]
        at += 4
        events.append((at - start, -1, -1, alloc))
    elif text[at:at + 3] == b"\x48\x81\xec":
        alloc = u32(text, at + 3)
        at += 7
        events.append((at - start, -1, -1, alloc))
    elif text[at:at + 4] == b"\x49\x89\xc3\xb8":
        alloc = u32(text, at + 4)
        if text[at + 8] != 0xE8:
            raise Wrong("the frame size in rax is not followed by a call")
        target = relocs_at.get(at + 9)
        if target is None or target[1] != REL_REL32 or symbols[target[0]]["name"] != "__chkstk":
            raise Wrong("the call after the frame size in rax does not name __chkstk")
        if text[at + 13:at + 16] != b"\x48\x29\xc4":
            raise Wrong("the call of __chkstk is not followed by sub rsp, rax")
        if text[at + 16:at + 19] != b"\x4c\x89\xd8":
            raise Wrong("rax is not taken back from r11 after the probe")
        events.append((at + 16 - start, -1, -1, alloc))
        at += 19
        probed = True
    if alloc >= 4096 and not probed:
        raise Wrong("a frame of %d bytes is entered without __chkstk" % alloc)
    # A function with a frame record pushes rbp first and points it at the saved one behind the allocation.
    record = False
    if events and events[0][2] == 5:
        base, size = None, 0
        if text[at:at + 4] == b"\x48\x8d\x6c\x24":
            base, size = text[at + 4], 5
        elif text[at:at + 4] == b"\x48\x8d\xac\x24":
            base, size = u32(text, at + 4), 8
        elif text[at:at + 4] == b"\x48\x8d\x2c\x24":
            base, size = 0, 4
        if base == alloc + 8 * (pushes - 1):
            record = True
            pushes -= 1
            at += size
        elif base is not None and pushes == 1:
            raise Wrong("rbp is rsp + %d, and the saved rbp lies at rsp + %d" % (base, alloc))
    if record:
        if (8 * pushes + alloc) % 16 != 0:
            raise Wrong("%d pushes and %d bytes leave rsp off a 16-byte boundary" % (pushes + 1, alloc))
    else:
        calls = any(text[off - 1] == 0xE8 and kind == REL_REL32 for off, (sym, kind) in relocs_at.items() if start < off < end)
        if calls and (8 + 8 * pushes + alloc) % 16 != 0:
            raise Wrong("%d pushes and %d bytes leave rsp off a 16-byte boundary at a call" % (pushes, alloc))
    saves = 0
    while True:
        k = at
        rex = 0
        if text[k] == 0x44:
            rex = 8
            k += 1
        if text[k:k + 2] != b"\x0f\x29" or text[k + 2] & 7 != 4 or text[k + 3] != 0x24:
            break
        mod, reg = text[k + 2] >> 6, ((text[k + 2] >> 3) & 7) + rex
        if mod == 0:
            disp, k = 0, k + 4
        elif mod == 1:
            disp, k = text[k + 4], k + 5
        elif mod == 2:
            disp, k = u32(text, k + 4), k + 8
        else:
            break
        if reg < 6:
            break
        if disp % 16 != 0:
            raise Wrong("xmm%d is saved at rsp + %d, which is not a 16-byte boundary" % (reg, disp))
        at = k
        saves += 1
        events.append((at - start, UWOP_XMM, reg, disp))
    return events, pushes + (1 if record else 0), alloc, probed, saves


def unwind_codes(xdata, at):
    """UNWIND_INFO at `at`: (prologue size, [(offset, op, info, operand)]) in the file's order."""
    if at + 4 > len(xdata):
        raise Wrong("the unwind data lies past .xdata")
    first, prolog, count, frame = xdata[at], xdata[at + 1], xdata[at + 2], xdata[at + 3]
    if first != 1:
        raise Wrong("the unwind data states version and flags 0x%02x, not version 1 with no handler" % first)
    if frame != 0:
        raise Wrong("the unwind data names a frame register")
    codes = []
    k = 0
    while k < count:
        off, word = xdata[at + 4 + 2 * k], xdata[at + 5 + 2 * k]
        op, info = word & 15, word >> 4
        operand, slots = 0, 1
        if op == UWOP_ALLOC_SMALL:
            operand = 8 * info + 8
        elif op == UWOP_ALLOC_LARGE:
            if info == 0:
                operand, slots = 8 * u16(xdata, at + 6 + 2 * k), 2
            else:
                operand, slots = u32(xdata, at + 6 + 2 * k), 3
        elif op == UWOP_XMM:
            operand, slots = 16 * u16(xdata, at + 6 + 2 * k), 2
        elif op == UWOP_XMM_FAR:
            operand, slots = u32(xdata, at + 6 + 2 * k), 3
        elif op != UWOP_PUSH:
            raise Wrong("unwind operation %d is not one the code generator writes" % op)
        codes.append((off, op, info, operand))
        k += slots
    if k != count:
        raise Wrong("the unwind codes do not fill the %d slots the description states" % count)
    return prolog, codes


def modrm_length(text, at):
    """The bytes of a ModRM operand at `at`: the byte itself, its SIB byte and its displacement."""
    mod, rm = text[at] >> 6, text[at] & 7
    length = 1
    if mod != 3 and rm == 4:
        length += 1
        if mod == 0 and text[at + 1] & 7 == 5:
            length += 4
    if mod == 0 and rm == 5:
        length += 4
    elif mod == 1:
        length += 1
    elif mod == 2:
        length += 4
    return length


def check_tls_sequence(text, read_at, offsets):
    """One thread-local address: from the relocation of `_tls_index` at `read_at` to the next SECREL offset."""
    if text[read_at - 2] != 0x8D or text[read_at - 1] & 0xC7 != 0x05 or text[read_at - 3] & 0xF8 != 0x48:
        raise Wrong("_tls_index at %d is not read through lea r, [rip + _tls_index]" % read_at)
    at = read_at + 4
    shifts = []
    blocks = []
    for _ in range(24):
        start = at
        gs = text[at] == 0x65
        at += 1 if gs else 0
        at += 1 if text[at] & 0xF0 == 0x40 else 0
        opcode = text[at]
        if opcode in (0x8D, 0x8B, 0x89, 0x01, 0x03, 0x63):
            length = modrm_length(text, at + 1)
            if gs:
                blocks.append(u32(text, at + 1 + length - 4))
            at += 1 + length
        elif opcode == 0xC1:
            if text[at + 1] >> 6 == 3 and (text[at + 1] >> 3) & 7 == 4:
                shifts.append(text[at + 2])
            at += 1 + modrm_length(text, at + 1) + 1
        else:
            raise Wrong("the thread-local address after %d holds an instruction that begins %s, which the sequence does not" % (read_at, text[start:start + 4].hex()))
        if any(start <= off < at for off in offsets):
            if blocks != [0x58]:
                raise Wrong("the thread's blocks are read from gs at %s, not once from gs:[0x58]" % (", ".join("0x%x" % b for b in blocks) or "nowhere"))
            if shifts != [3]:
                raise Wrong("the image's index is scaled by a shift of %s, and a block's address is 8 bytes: a shift of 3" % (", ".join(str(s) for s in shifts) or "nothing"))
            return
    raise Wrong("no thread-local offset follows the read of _tls_index at %d" % read_at)


def check(path, naked, want_tls):
    sections, symbols = read(path)
    by_name = {}
    for idx, s in enumerate(sections):
        by_name.setdefault(s["name"], idx)
    if ".text" not in by_name:
        raise Wrong("the object has no .text")
    text_index = by_name[".text"]
    text = sections[text_index]["bytes"]
    for s in sections:
        # A jump table's entry is its block's distance from the table: REL32, in .rdata.
        allowed = {".text": (REL_REL32, REL_SECREL), ".pdata": (REL_ADDR32NB,), ".rdata": (REL_ADDR64, REL_REL32)}.get(s["name"], (REL_ADDR64,))
        for off, sym, kind in s["relocs"]:
            if kind not in allowed:
                raise Wrong("%s has a relocation of type %d at %d" % (s["name"], kind, off))
            if sym not in symbols:
                raise Wrong("%s has a relocation naming symbol %d, which is not a symbol" % (s["name"], sym))
    relocs_at = {off: (sym, kind) for off, sym, kind in sections[text_index]["relocs"]}
    functions = sorted((s["value"], s["name"]) for s in symbols.values() if s["section"] == text_index + 1 and s["type"] == 0x20)
    starts = [f[0] for f in functions]
    rows = {}
    if ".pdata" in by_name:
        pdata = sections[by_name[".pdata"]]
        xdata = sections[by_name[".xdata"]]["bytes"] if ".xdata" in by_name else b""
        if len(pdata["bytes"]) % 12 != 0:
            raise Wrong(".pdata is %d bytes, not rows of 12" % len(pdata["bytes"]))
        prel = {off: (sym, kind) for off, sym, kind in pdata["relocs"]}
        if len(prel) != len(pdata["bytes"]) // 4:
            raise Wrong(".pdata has %d relocations for %d fields" % (len(prel), len(pdata["bytes"]) // 4))
        for r in range(len(pdata["bytes"]) // 12):
            fields = []
            for f in range(3):
                if 12 * r + 4 * f not in prel:
                    raise Wrong(".pdata row %d field %d has no relocation" % (r, f))
                fields.append((symbols[prel[12 * r + 4 * f][0]], u32(pdata["bytes"], 12 * r + 4 * f)))
            (begin, b_add), (finish, e_add), (unwind, u_add) = fields
            if begin["section"] != text_index + 1 or b_add != 0 or begin["value"] not in starts:
                raise Wrong(".pdata row %d does not begin at a function's symbol" % r)
            if finish["name"] != begin["name"]:
                raise Wrong(".pdata row %d ends relative to %s, not to its own function %s" % (r, finish["name"], begin["name"]))
            if unwind["section"] != by_name.get(".xdata", -2) + 1:
                raise Wrong(".pdata row %d names unwind data outside .xdata" % r)
            if begin["name"] in rows:
                raise Wrong("%s has two .pdata rows" % begin["name"])
            rows[begin["name"]] = (begin["value"], begin["value"] + e_add, unwind["value"] + u_add)
    pushes_total = saves_total = probed_total = 0
    for k, (start, name) in enumerate(functions):
        limit = starts[k + 1] if k + 1 < len(starts) else len(text)
        if name not in rows:
            if name in naked:
                continue
            raise Wrong("function %s has no .pdata row" % name)
        if name in naked:
            raise Wrong("naked function %s has a .pdata row" % name)
        _, end, info = rows[name]
        body = text[start:limit].rstrip(b"\0")
        if not (start < end <= limit) or limit - end >= 16 or any(text[end:limit]):
            raise Wrong("%s: the .pdata row ends at %s + %d, and the function's last byte that is not padding is at %s + %d" % (
                name, name, end - start, name, len(body) - 1))
        try:
            events, pushes, alloc, probed, saves = decode_prologue(text, start, end, relocs_at, symbols)
            prolog, codes = unwind_codes(xdata, info)
        except Wrong as e:
            raise Wrong("%s: %s" % (name, e))
        want = []
        for off, op, reg, value in reversed(events):
            if op == UWOP_PUSH:
                want.append((off, UWOP_PUSH, reg, 0))
            elif op == UWOP_XMM:
                want.append((off, UWOP_XMM, reg, value))
            else:
                want.append((off, UWOP_ALLOC_SMALL if value <= 128 else UWOP_ALLOC_LARGE, None, value))
        got = [(off, op, None if op in (UWOP_ALLOC_SMALL, UWOP_ALLOC_LARGE) else info, operand) for off, op, info, operand in codes]
        if got != want:
            for g, w in zip(got + [None] * len(want), want + [None] * len(got)):
                if g != w:
                    raise Wrong("%s: the prologue %s, and the unwind data %s" % (name, describe(w, "has"), describe(g, "says")))
        if prolog != (events[-1][0] if events else 0):
            raise Wrong("%s: the unwind data states a prologue of %d bytes, and its last instruction ends at %d" % (name, prolog, events[-1][0]))
        pushes_total += pushes
        saves_total += saves
        probed_total += 1 if probed else 0
    tls_reads = sum(1 for off, sym, kind in sections[text_index]["relocs"] if kind == REL_REL32 and symbols[sym]["name"] == "_tls_index")
    tls_offsets = sum(1 for off, sym, kind in sections[text_index]["relocs"] if kind == REL_SECREL)
    if tls_reads != tls_offsets:
        raise Wrong("%d thread-local offsets are added and _tls_index is read %d times" % (tls_offsets, tls_reads))
    if want_tls and tls_offsets == 0:
        raise Wrong("the object reads no thread-local")
    secrel_at = [off for off, sym, kind in sections[text_index]["relocs"] if kind == REL_SECREL]
    for off, sym, kind in sections[text_index]["relocs"]:
        if kind == REL_REL32 and symbols[sym]["name"] == "_tls_index":
            check_tls_sequence(text, off, secrel_at)
    print("%d functions, %d unwind rows, %d pushes, %d xmm saves, %d probed frames, %d thread-local reads" % (
        len(functions), len(rows), pushes_total, saves_total, probed_total, tls_offsets))


def describe(code, verb):
    if code is None:
        return "%s nothing more" % verb
    off, op, reg, value = code
    if op == UWOP_PUSH:
        return "%s a push of %s ending at %d" % (verb, REG[reg], off)
    if op in (UWOP_XMM, UWOP_XMM_FAR):
        return "%s a save of xmm%d at rsp + %d ending at %d" % (verb, reg, value, off)
    return "%s an allocation of %d bytes ending at %d" % (verb, value, off)


def main():
    args = sys.argv[1:]
    naked, want_tls, path = set(), False, None
    k = 0
    while k < len(args):
        if args[k] == "--naked":
            naked.add(args[k + 1])
            k += 2
        elif args[k] == "--tls":
            want_tls = True
            k += 1
        else:
            path = args[k]
            k += 1
    try:
        check(path, naked, want_tls)
    except Wrong as e:
        print("decisive: %s" % e)
        sys.exit(1)
    except (OSError, struct.error, IndexError, ValueError, KeyError) as e:
        print("CHECK NOT RUN: %s is not read as a COFF object: %r" % (path, e))
        sys.exit(2)


main()
