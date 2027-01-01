#!/usr/bin/env python3
"""loop_heads.py EXE PART...: every loop of the functions of EXE (an x86_64 ELF) whose name holds a PART turns by a
conditional branch to a 16-byte boundary. Each function has to have a loop. Reads objdump's disassembly."""

import re
import subprocess
import sys


def main():
    exe, parts = sys.argv[1], sys.argv[2:]
    text = subprocess.run(["objdump", "-d", "--no-show-raw-insn", exe], check=True, capture_output=True, text=True).stdout
    loops, wrong, name = {}, [], None
    for line in text.splitlines():
        head = re.match(r"^[0-9a-f]+ <\*?(.*)>:$", line)
        if head:
            name = head.group(1)
            if any(p in name for p in parts):
                loops.setdefault(name, 0)
            continue
        if name not in loops:
            continue
        branch = re.match(r"^\s*([0-9a-f]+):\s+(j[a-z]+)\s+([0-9a-f]+) <", line)
        if not branch:
            continue
        at, op, target = int(branch.group(1), 16), branch.group(2), int(branch.group(3), 16)
        if target > at:
            continue
        loops[name] += 1
        if op == "jmp":
            wrong.append(f"{name}: the loop at {target:x} turns by a jmp at {at:x}")
        if target % 16:
            wrong.append(f"{name}: the loop head {target:x} is off a 16-byte boundary")
    missing = [p for p in parts if not any(p in n for n in loops)]
    wrong += [f"no function {p}" for p in missing]
    wrong += [f"{n}: no loop" for n, count in loops.items() if count == 0]
    for one in wrong:
        print("decisive:", one)
    print(f"{len(loops)} functions, {sum(loops.values())} loops, {len(wrong)} wrong")
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
