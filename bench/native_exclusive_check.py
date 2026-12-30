#!/usr/bin/env python3
"""Every exclusive load of an object reaches its exclusive store over register instructions alone.

  native_exclusive_check.py <llvm-objdump> <object>...

A load, a store or a call between the two clears the exclusive monitor on Apple silicon, and the loop never ends; qemu
does not show it, so the emitted instructions are read. Exit 1 for a pair with anything else in it, 2 for an object that
cannot be read or when the objects hold no pair at all.
"""
import re
import subprocess
import sys

LINE = re.compile(r"^\s*([0-9a-f]+):\s+([a-z][a-z0-9.]*)\s*(.*)$")
LOAD = re.compile(r"^lda?xr[bh]?$")
STORE = re.compile(r"^stl?xr[bh]?$")
# What the loops compute with between the load and the store; none of these can touch memory.
REGISTER_ONLY = {"add", "sub", "and", "orr", "orn", "eor", "mvn", "mov", "cmp", "subs", "csel", "b.ne",
                 "sxtb", "sxth", "sxtw", "uxtb", "uxth", "sbfm", "ubfm", "sbfx", "ubfx"}


def pairs(tool, path):
    run = subprocess.run([tool, "-d", "--no-show-raw-insn", path], capture_output=True, text=True, timeout=300)
    if run.returncode:
        print(f"INVALID {path}: {run.stderr}")
        sys.exit(2)
    code = [m.groups() for m in map(LINE.match, run.stdout.splitlines()) if m]
    found, wrong, open_at = 0, [], None
    for address, mnemonic, operands in code:
        if LOAD.match(mnemonic):
            if open_at:
                wrong.append(f"{open_at}: an exclusive load with no store before the next one")
            open_at = address
        elif STORE.match(mnemonic):
            if open_at is None:
                wrong.append(f"{address}: an exclusive store with no load before it")
            found += 1
            open_at = None
        elif open_at is not None and mnemonic not in REGISTER_ONLY:
            wrong.append(f"{address}: `{mnemonic} {operands.strip()}` between the exclusive load at {open_at} and its store")
    if open_at:
        wrong.append(f"{open_at}: an exclusive load with no store")
    return found, wrong


def main():
    tool, paths = sys.argv[1], sys.argv[2:]
    total, bad = 0, 0
    for path in paths:
        found, wrong = pairs(tool, path)
        total += found
        for text in wrong[:5]:
            print(f"{path}: {text}")
        bad += len(wrong)
    if bad:
        print(f"exclusive pairs: {bad} instructions inside a pair or without one")
        sys.exit(1)
    if not total:
        print("exclusive pairs: INVALID, no pair in any object")
        sys.exit(2)
    print(f"exclusive pairs: {total} in {len(paths)} objects, registers alone between each load and its store")


if __name__ == "__main__":
    main()
