#!/usr/bin/env python3
"""allocates.py FILE.ll...: what the runtime calls where it may not allocate, read from hosted's IR (--single-module --emit llvm-ir).

The monitor and the mark's helpers are threads no stop knows of, and the pool's `grow` is called with the scheduler's lock held or
the runtime's taken: an allocation there meets a sweep, or waits on its own lock. A run meets that once in many, so every call is
followed instead, to `IyiHeap.take` or `IyiHeap.take_object`, which every allocation of the runtime's comes through, or an
entry codegen calls:

- from `IyiWorkers.monitor`, whose thread has no scheduler state (`state_id` answers 0);
- from `IyiMark.helper_main`, the same;
- from `IyiWorkers.grow` with the scheduler's lock held here, and with the runtime's not free.

A def that asks one of these is walked a way at a time, with the answer known; of any other every call counts, and every def it names.
A def that does not return is not followed, nor is a block that only leads to one: the program ends there, a panic's message made. A call through a pointer names no def and is not seen.
Prints the calls that lead to each allocation and exits 1; 2 when a def this starts from is not in the file."""
import re
import sys

NAME = r'@("(?:[^"\\]|\\.)*"|[\w.$-]+)'
LOCAL = r'%(?:"[^"]*"|[\w.$-]+)'
ENTRY = re.compile(r"__iyi_(malloc|new|realloc)")
TAKES = ("IyiHeap::take", "IyiHeap::take_object")
MONITOR, HELPER, GROW = "IyiWorkers::monitor", "IyiMark::helper_main", "IyiWorkers::grow"
STATE, HELD, FREE = "IyiScheduler::state_id", "IyiSchedLock::held_here?", "IyiWorkers::runtime_lock_free?"
MOST_WAYS = 200000


def plain(name):
    """A def's name as the source has it: Windows' symbols spell punctuation `.3A.`."""
    name = name.strip('"')
    while re.search(r"\.[0-9A-F]{2}\.", name):
        name = re.sub(r"\.([0-9A-F]{2})\.", lambda m: chr(int(m[1], 16)), name)
    return name


def is_def(name, wanted):
    return re.fullmatch(r"\*?" + re.escape(wanted) + r"(<.*>)?(:[^:].*)?", plain(name)) is not None


def ends(name):
    return re.search(r":NoReturn(\$runtime)?$", plain(name)) is not None or plain(name).startswith("__iyi_raise")


def read(path):
    """Every def's blocks: {name: {label: [line]}}, the first block first."""
    defs, blocks, lines = {}, None, None
    for line in open(path, encoding="utf-8", errors="replace"):
        if line.startswith("define"):
            blocks = defs[re.search(NAME + r"\(", line)[1]] = {}
            lines = blocks[""] = []
        elif line.startswith("}"):
            blocks = None
        elif blocks is not None:
            label = re.match(r'("[^"]*"|[\w.$-]+):', line)
            if label:
                if not blocks.get("", True):
                    del blocks[""]
                lines = blocks[label[1]] = []
            elif line.strip():
                lines.append(line.split(", !dbg")[0].strip())
    return {name: without_ends(blocks) for name, blocks in defs.items()}


def leads(lines):
    """The labels a block goes on to."""
    return re.findall(rf"\blabel %({LOCAL[1:]})", " ".join(lines))


def without_ends(blocks):
    """The blocks but those from which every way comes to `unreachable`."""
    ended, more = set(), True
    while more:
        more = False
        for label, lines in blocks.items():
            if label in ended:
                continue
            on = leads(lines)
            if (lines and lines[-1].startswith("unreachable")) or (on and all(way in ended for way in on)):
                ended.add(label)
                more = True
    first = next(iter(blocks))
    return {label: lines for label, lines in blocks.items() if label not in ended or label == first}


def named(lines):
    return [name for line in lines for name in re.findall(NAME, line)]


def ways(blocks, answers):
    """The lines run on some way through a def, where the calls ANSWERS names give the values it says."""
    first = next(iter(blocks))
    todo, seen, ran = [(first, None, {})], set(), {}
    while todo:
        label, before, known = todo.pop()
        key = (label, before, frozenset(known.items()))
        if key in seen or label not in blocks:
            continue
        seen.add(key)
        if len(seen) > MOST_WAYS:
            sys.exit("allocates.py: a def has too many ways through it")
        known, ran[label] = dict(known), blocks[label]

        def value(text):
            """A number where it is known, else the name of what it is, so that a branch on that settles every copy of it."""
            if text in ("true", "false"):
                return int(text == "true")
            if re.fullmatch(r"-?\d+", text):
                return int(text)
            return known.get(text, text) if text.startswith("%") else None

        for line in blocks[label]:
            store = re.match(rf"store \S+ (\S+), ptr ({LOCAL})(,|$)", line)
            if store:
                known["*" + store[2]] = value(store[1])
            made = re.match(rf"({LOCAL}) = (.*)", line)
            if not made:
                continue
            into, does = made[1], made[2]
            got = None
            known = {name: v for name, v in known.items() if v != into}
            call = re.search(r"\b(?:call|invoke)\b.*?" + NAME + r"\(", does)
            if call:
                got = next((answer for name, answer in answers.items() if is_def(call[1], name)), None)
            elif load := re.match(rf"load \S+, ptr ({LOCAL})", does):
                got = known.get("*" + load[1])
            elif compare := re.match(r"icmp (eq|ne) \S+ (\S+), (\S+)", does):
                a, b = value(compare[2]), value(compare[3])
                got = int((a == b) == (compare[1] == "eq")) if isinstance(a, int) and isinstance(b, int) else None
            elif flip := re.match(r"xor i1 (\S+), true", does):
                got = 1 - value(flip[1]) if isinstance(value(flip[1]), int) else None
            elif does.startswith("phi"):
                got = next((value(v) for v, way in re.findall(rf"\[ (\S+), %({LOCAL[1:]}) \]", does) if way == before), None)
            known[into] = got
            known = {name: v for name, v in known.items() if v is not None}
        last = " ".join(blocks[label])
        branch = re.search(rf"\bbr i1 (\S+), label %({LOCAL[1:]}), label %({LOCAL[1:]})", last)
        if branch:
            asked = value(branch[1])
            for way, target in ((1, branch[2]), (0, branch[3])):
                if not isinstance(asked, int):
                    todo.append((target, label, {name: way if v == asked else v for name, v in known.items()} | {asked: way}))
                elif asked == way:
                    todo.append((target, label, known))
        else:
            todo += [(target, label, known) for target in leads(blocks[label])]
    return [line for lines in ran.values() for line in lines]


def follow(defs, start, answers):
    """Each allocating call reached from START, as the names that lead to it."""
    came, todo, found = {start: None}, [start], []
    while todo:
        name = todo.pop(0)
        lines = [line for block in defs[name].values() for line in block]
        if any(is_def(other, asked) for other in named(lines) for asked in answers):
            lines = ways(defs[name], answers)
        for other in dict.fromkeys(named(lines)):
            if ENTRY.match(plain(other)) or any(is_def(other, take) for take in TAKES):
                path = [name]
                while came[path[-1]]:
                    path.append(came[path[-1]])
                found.append([plain(step) for step in reversed(path)] + [plain(other)])
            elif other in defs and other not in came and not ends(other):
                came[other] = name
                todo.append(other)
    return found, came


def main():
    bad = 0
    for path in sys.argv[1:]:
        defs = read(path)
        if not any(is_def(name, TAKES[0]) for name in defs):
            print(f"allocates.py: {TAKES[0]} is not in {path}")
            sys.exit(2)
        for wanted, where, answers in ((MONITOR, "the monitor", {STATE: 0}), (HELPER, "a mark's helper", {STATE: 0}),
                                       (GROW, "grow, the scheduler's lock held", {HELD: 1}), (GROW, "grow, the runtime's lock taken", {FREE: 0})):
            start = next((name for name in defs if is_def(name, wanted)), None)
            if start is None:
                print(f"allocates.py: {wanted} is not in {path}")
                sys.exit(2)
            found, came = follow(defs, start, answers)
            if wanted == MONITOR and not any(is_def(name, GROW) for name in came):
                print(f"allocates.py: {path}: the monitor's way to {GROW} is not seen, so this reads nothing")
                sys.exit(2)
            for steps in found:
                print(f"{where} allocates: {' > '.join(steps)}")
            bad += len(found)
            if not found:
                print(f"{where}: {len(came)} defs followed, no allocation")
    sys.exit(1 if bad else 0)


main()
