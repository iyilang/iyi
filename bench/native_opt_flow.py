#!/usr/bin/env python3
"""native_opt_flow.py OPT PASSES FIRST LAST: what iyi-opt's PASSES do to control flow, against an interpreter.

Each seed is a function whose blocks form a random graph that only goes forward. Its branches ask a few truth values again and
again, or compare one value with constants, and its blocks store, add and carry phis. The function before the passes and after
them runs on the same inputs: the stores, in order, and the result must be the same. Exits 1 when one differs, breaks the
form of the IR or is refused.
"""
import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path

HEADER = """; iyi-ir 1
source_filename = "flow"
target triple = "x86_64-unknown-linux-gnu"
target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
"""
ORDERS = ["ult", "ule", "ugt", "uge", "slt", "sle", "sgt", "sge"]
RUNS = 24
FILE_FUNCTIONS = 200


def generate(rng, name):
    """The text of one function."""
    count = rng.randint(6, 16)
    kind = "i32" if rng.random() < .6 else "i8"
    preds, succs = {k: [] for k in range(count)}, {count - 1: []}
    for k in range(count - 1):
        ways = {min(count - 1, k + 1 + int(rng.expovariate(.8))) for _ in range(2)}
        succs[k] = rng.sample(sorted(ways), len(ways)) if rng.random() < .7 else [min(ways)]
        for s in succs[k]:
            preds[s].append(k)
    reached = {0}
    for k in range(count):
        if k in reached:
            reached |= set(succs[k])
    order = sorted(reached)
    preds = {k: [p for p in preds[k] if p in reached] for k in order}
    above = {0: {0}}
    for k in order[1:]:
        above[k] = set.intersection(*[above[p] for p in preds[k]]) | {k}
    names = 0

    def fresh():
        nonlocal names
        names += 1
        return f"%v{names}"

    asked, first = ["%c", "%d"], []
    for _ in range(rng.randint(1, 3)):
        asked.append(fresh())
        first.append(f"  {asked[-1]} = icmp {rng.choice(ORDERS + ['eq', 'ne'])} {kind} %{rng.choice('xyz')}, {rng.randint(-6, 20)}")
    if rng.random() < .7:
        asked = asked[:2] if rng.random() < .5 else [asked[0]] * 3 + asked[2:3]
    ranged = rng.choice("xyz") if rng.random() < .4 else None
    made, text, joined, tests = {}, [], {}, {}
    for k in order:
        phis = [fresh() for _ in range(rng.choice([0, 1, 1, 2]))] if len(preds[k]) > 1 else []
        own, body = list(phis), []
        seen = [v for d in above[k] - {k} for v in made[d]] + ["%x", "%y", "%z"] + phis
        bare = ranged and len(preds[k]) == 1 and rng.random() < .8
        # The compares of the blocks above: one is asked again, or kept as a number.
        behind = [v for d in sorted(above[k] - {k}) for v in tests.get(d, [])]
        if behind and rng.random() < .25:
            kept = fresh()
            body += [f"  {kept} = zext i1 {rng.choice(behind)} to {kind}", f"  store {kind} {kept}, ptr %p, align 1"]
        for _ in range(0 if bare else rng.choice([0, 0, 1, 1, 2, 3])):
            if rng.random() < .45:
                body.append(f"  store {kind} {rng.choice(seen)}, ptr %p, align 1")
            else:
                v = fresh()
                body.append(f"  {v} = {rng.choice(['add', 'sub', 'xor', 'and'])} {kind} {rng.choice(seen)}, {rng.choice(seen + [str(rng.randint(-5, 40))])}")
                seen.append(v)
                own.append(v)
        made[k] = own
        if not succs[k]:
            body.append(f"  ret {kind} {rng.choice(seen)}")
        elif len(succs[k]) == 1:
            body.append(f"  br label %b{succs[k][0]}")
        else:
            cond = rng.choice(behind if behind and rng.random() < .25 else asked)
            if len(preds[k]) > 1 and rng.random() < .3:
                cond = joined[k] = fresh()
            if k not in joined and rng.random() < (.9 if ranged else .2):
                cond = fresh()
                tests[k] = [cond]
                body.append(f"  {cond} = icmp {rng.choice(ORDERS)} {kind} %{ranged or rng.choice('xyz')}, {rng.randint(-6, 20)}")
            body.append(f"  br i1 {cond}, label %b{succs[k][0]}, label %b{succs[k][1]}")
        text.append((k, phis, body))
    blocks = []
    for k, phis, body in text:
        lines = [f"b{k}:"]
        blocks.append(lines)
        for v in phis:
            values = [rng.choice([w for d in above[p] for w in made[d]] + ["%x", "%y", "%z", str(rng.randint(-3, 9))]) for p in preds[k]]
            lines.append(f"  {v} = phi {kind} " + ", ".join(f"[ {w}, label %b{p} ]" for w, p in zip(values, preds[k])))
        if k in joined:
            # What `a && b` leaves: a truth value known on some of the ways in.
            values = [rng.choice(["true", "false", "false", "%c", "%d"]) for _ in preds[k]]
            lines.append(f"  {joined[k]} = phi i1 " + ", ".join(f"[ {w}, label %b{p} ]" for w, p in zip(values, preds[k])))
        lines += (first if k == 0 else []) + body
    if rng.random() < .5:  # the blocks behind the first need not stand in the order the program goes
        rest = blocks[1:]
        rng.shuffle(rest)
        blocks[1:] = rest
    lines = [line for block in blocks for line in block]
    return f"define external {kind} @{name}({kind} %x, {kind} %y, {kind} %z, i1 %c, i1 %d, ptr %p) {{\n" + "\n".join(lines) + "\n}\n"


def parse(text):
    """Each function as its first block's name and its blocks' lines."""
    functions = {}
    for found in re.finditer(r"(?ms)^define \w+ \w+ @(\w+)\(.*?\{\n(.*?)^\}", text):
        blocks, name = {}, None
        for line in found[2].splitlines():
            if re.match(r"[\w.]+:$", line):
                name = line[:-1]
                blocks[name] = []
            elif line.strip():
                blocks[name].append(line.strip())
        functions[found[1]] = (next(iter(blocks)), blocks)
    return functions


def signed(value, bits):
    return value - (1 << bits) if value >> (bits - 1) & 1 else value


def execute(function, inputs):
    """The stores of one run, in order, and its result."""
    name, blocks = function
    values, came, stores = dict(inputs), None, []

    def read(text, bits):
        known = {"true": 1, "false": 0}.get(text)
        return (known if known is not None else values[text] if text[0] == "%" else int(text)) & ((1 << bits) - 1)

    def compare(order, bits, a, b):
        if order in ("eq", "ne"):
            return int((a == b) == (order == "eq"))
        if order[0] == "s":
            a, b = signed(a, bits), signed(b, bits)
        return int(a == b if a == b and order[2] == "e" else a < b if order[1] == "l" else a > b)

    operations = {"add": lambda a, b: a + b, "sub": lambda a, b: a - b, "mul": lambda a, b: a * b, "xor": lambda a, b: a ^ b,
                  "and": lambda a, b: a & b, "or": lambda a, b: a | b, "shl": lambda a, b: a << (b & 63)}
    while True:
        lines, arrived, following = blocks[name], {}, None
        for line in lines:
            if m := re.match(r"(%\S+) = phi i(\d+) (.*)", line):
                ways = {p: v for v, p in re.findall(r"\[ (\S+), label %([\w.]+) \]", m[3])}
                if came not in ways:
                    raise ValueError(f"{name}: a phi has no value for {came}")
                arrived[m[1]] = read(ways[came], int(m[2]))
                continue
            values.update(arrived)
            arrived = {}
            if m := re.match(r"store i(\d+) (\S+), ptr", line):
                stores.append(read(m[2], int(m[1])))
            elif m := re.match(r"(%\S+) = icmp (\w+) i(\d+) (\S+), (\S+)", line):
                values[m[1]] = compare(m[2], int(m[3]), read(m[4], int(m[3])), read(m[5], int(m[3])))
            elif m := re.match(r"(%\S+) = (\w+)(?: nuw| nsw| disjoint)* i(\d+) (\S+), (\S+)$", line):
                values[m[1]] = operations[m[2]](read(m[4], int(m[3])), read(m[5], int(m[3]))) & ((1 << int(m[3])) - 1)
            elif m := re.match(r"(%\S+) = (zext|sext|trunc)(?: nuw| nsw| nneg)* i(\d+) (\S+) to i(\d+)", line):
                value = read(m[4], int(m[3]))
                values[m[1]] = (signed(value, int(m[3])) if m[2] == "sext" else value) & ((1 << int(m[5])) - 1)
            elif m := re.match(r"(%\S+) = select i1 (\S+), i(\d+) (\S+), i\d+ (\S+)", line):
                values[m[1]] = read(m[4] if read(m[2], 1) else m[5], int(m[3]))
            elif m := re.match(r"ret i(\d+) (\S+)", line):
                return stores, read(m[2], int(m[1]))
            elif m := re.match(r"br label %([\w.]+)", line):
                following = m[1]
            elif m := re.match(r"br i1 (\S+), label %([\w.]+), label %([\w.]+)", line):
                following = m[2] if read(m[1], 1) else m[3]
            else:
                raise ValueError("no rule to run: " + line)
        came, name = name, following


def main():
    tool, passes, first, last = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
    changed = wrong = 0
    with tempfile.TemporaryDirectory() as work:
        for start in range(first, last, FILE_FUNCTIONS):
            seeds = range(start, min(last, start + FILE_FUNCTIONS))
            source = HEADER + "\n".join(generate(random.Random(seed), f"f{seed}") for seed in seeds)
            path = Path(work) / "flow.ir"
            with open(path, "w", encoding="utf-8", newline="\n") as out:
                out.write(source)
            made = subprocess.run([tool, "run", "--verify-each", passes, str(path)], capture_output=True, text=True, encoding="utf-8")
            if made.returncode != 0:
                print(f"seeds {start} to {seeds[-1]}: {made.stderr.strip()[:300]}")
                wrong += 1
                continue
            before, after = parse(source), parse(made.stdout)
            for seed in seeds:
                old, new = before[f"f{seed}"], after[f"f{seed}"]
                if old[1].keys() == new[1].keys() and sum(map(len, old[1].values())) == sum(map(len, new[1].values())):
                    continue
                changed += 1
                rng = random.Random(seed + 1)
                for _ in range(RUNS):
                    inputs = {f"%{v}": rng.choice([rng.randint(-8, 22), rng.getrandbits(32)]) for v in "xyz"}
                    inputs.update({"%c": rng.getrandbits(1), "%d": rng.getrandbits(1)})
                    try:
                        expected, found = execute(old, inputs), execute(new, inputs)
                    except (KeyError, ValueError) as problem:
                        print(f"seed {seed}: {problem}")
                    else:
                        if expected == found:
                            continue
                        print(f"seed {seed}: {inputs}: {expected} became {found}")
                    wrong += 1
                    break
    print(f"flow: {passes}: {last - first} functions, {changed} rewritten, {wrong} wrong")
    return 1 if wrong or not changed else 0


if __name__ == "__main__":
    sys.exit(main())
