#!/usr/bin/env python3
"""native_frame_flow.py EXECUTABLE...: the unwind table of an x86_64 ELF executable against its code.

Every function `.eh_frame` describes is walked from its first instruction along every branch, with the distance from the
stack pointer to the caller's frame and the place rbp was saved at. At each instruction the table's row must say the same: a
wrong row sends the walk of a panic's backtrace, or a debugger's, into the middle of a frame. Nothing iyi compiles unwinds on
Linux or darwin, so no value lives into a landing pad there and the rows are all a frame promises.

Exits 1 when a row differs from the code. The walk reads GNU objdump's text.
"""
import bisect
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent / "lib"))
import elf_tables  # noqa: E402

NUMBER = r"(-?0x[0-9a-f]+)"


def disassemble(path):
    """address -> (mnemonic, operands), and the address after each."""
    code, order = {}, []
    text = subprocess.run(["objdump", "-d", "--no-show-raw-insn", "-j", ".text", path], capture_output=True, text=True, errors="replace", check=True).stdout
    for found in re.finditer(r"(?m)^ *([0-9a-f]+):\t(\S+) *([^\n<#]*)", text):
        code[int(found[1], 16)] = (found[2], found[3].strip())
        order.append(int(found[1], 16))
    return code, dict(zip(order, order[1:]))


def walk(code, after, start, size):
    """address -> {(distance to the caller's frame, where rbp is saved from it, whether rbp still is the caller's)}."""
    seen, work = {}, [(start, (8, None, True))]
    while work:
        at, state = work.pop()
        if not start <= at < start + size or at not in code or state in seen.setdefault(at, set()):
            continue
        seen[at].add(state)
        if len(seen[at]) > 8:
            continue
        name, operands = code[at]
        frame, saved, own = state
        if name.startswith("push"):
            frame += 8
            if operands == "%rbp" and own:
                saved = -frame
        elif name.startswith("pop"):
            frame -= 8
            own = own or operands == "%rbp"
        elif operands.endswith(",%rsp"):
            if (found := re.fullmatch(r"\$" + NUMBER + ",%rsp", operands)) and name[:3] in ("sub", "add"):
                frame += int(found[1], 16) * (1 if name[:3] == "sub" else -1)
            elif (found := re.fullmatch(NUMBER + r"\(%rsp\),%rsp", operands)) and name[:3] == "lea":
                frame -= int(found[1], 16)
            elif name[:3] not in ("cmp", "tes"):
                continue  # a stack pointer the walk cannot follow: a fiber's switch, an aligned frame
        elif found := re.fullmatch(r"%rbp,(?:" + NUMBER + r")?\(%rsp\)", operands):
            if own and saved is None:
                saved = int(found[1] or "0", 16) - frame
        elif operands.endswith(",%rbp") and name[:3] not in ("cmp", "tes", "ucom") or operands == "%rbp" and name[:3] in ("inc", "dec", "not", "neg", "set"):
            found = re.fullmatch(r"(?:" + NUMBER + r")?\(%rsp\),%rbp", operands)
            own = bool(found) and saved is not None and int(found[1] or "0", 16) - frame == saved
        state = (frame, saved, own)
        if name.startswith("ret") or name.startswith("ud2") or name.startswith("hlt"):
            continue
        if name.startswith("jmp") or re.fullmatch(r"j[a-z]+", name):
            if found := re.match(r"(?:0x)?([0-9a-f]+)$", operands):
                work.append((int(found[1], 16), state))
            if name.startswith("jmp"):
                continue
        if at in after:
            work.append((after[at], state))
    return seen


def check(path):
    elf = elf_tables.Elf(Path(path).read_bytes())
    frame, _, cies, fdes = elf_tables.unwind(elf)
    names = {value: name for value, _, name in elf.symbols()}
    code, after = disassemble(path)
    wrong = places = 0
    for fde in fdes:
        rows = elf_tables.cfa_rows(frame, cies, fde, elf.machine)
        starts, start = [r[0] for r in rows], fde[0]
        for at, states in sorted(walk(code, after, start, fde[1]).items()):
            row = rows[bisect.bisect_right(starts, at - start) - 1][1]
            found = re.fullmatch(r"rsp\+(\d+)(?: rbp@cfa([+-]\d+))?", row)
            places += 1
            for distance, saved, own in states:
                if not found or int(found[1]) != distance or not own and found[2] is None or found[2] is not None and saved is not None and int(found[2]) != saved:
                    wrong += 1
                    if wrong <= 12:
                        print(f"{path}: {names.get(start, hex(start))}+{at - start} ({' '.join(code[at])}): the table says {row}, the code {distance}, rbp {'untouched' if own else 'changed'}, saved at {saved}")
                    break
    print(f"frame flow: {path}: {len(fdes)} functions, {places} instructions, {wrong} rows wrong")
    return wrong


if __name__ == "__main__":
    sys.exit(1 if sum([check(path) for path in sys.argv[1:]]) else 0)
