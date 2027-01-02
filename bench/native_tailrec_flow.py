#!/usr/bin/env python3
"""native_tailrec_flow.py COMPILE_NATIVE TARGET FIRST LAST: functions that call themselves or each other, built with and without --release.

Each seed is a method with branches that call it again in the ways a loop can be made of (the result returned as it came,
joined by a wrapping sum, product, and, or, xor, or dropped) and in ways none can (a read, a write or an unrelated
operation behind the call, a cleanup, two calls), over integers, aggregates, unions, a struct receiver, and arrays and
objects made in one round and read in the next. The default build keeps every call; --release makes loops of them. Both
print the same results for the same small numbers, and the --release build of a function whose calls can all be loops runs
two million rounds, which no stack holds. Exits 1 when a program differs, does not build or does not get there.

Every third seed is two or three functions or methods that call each other, of one signature or of several, with more
integers and floats than the registers carry, results in registers and in memory, and a slot of the frame whose address is
passed on. --release jumps where a call's result is returned as it came.
"""
import os
import random
import subprocess
import sys
import tempfile
from pathlib import Path

PER_PROGRAM = 40
DEEP = 2_000_000
# A result of this many words travels in memory on every target.
WIDE = 10
JOINS = ["&+", "&*", "&", "|", "^"]


def value(rng):
    """An Int64 expression over the parameters."""
    a = rng.choice(["a", "b", "n", "a", "b", str(rng.randint(-9, 9)) + "_i64"])
    b = rng.choice(["a", "b", "n", str(rng.randint(1, 1000)) + "_i64"])
    return rng.choice([a, f"({a} &+ {b})", f"({a} ^ {b})", f"({a} &* {b})", f"({a} &- {b})", f"({a} | {b})"])


def function(rng, k):
    """The source of one function, what its main line prints, and whether every call of it can be a loop."""
    name = f"f{k}"
    kind = rng.choice(["int", "int", "int", "int", "pair", "maybe", "nil", "bool", "struct", "held", "closure", "narrow", "chain"])
    join = rng.choice(JOINS)
    deep = True
    # One operation a function: a test of the other stays a call.
    tested = rng.choice(["&&", "||"]) if kind == "bool" else None

    def call(n="n &- 1", a=None, b=None):
        a = a or value(rng)
        b = b or value(rng)
        if rng.random() < .2:
            a, b = "b", "a"
        extra = ""
        if kind == "held":
            extra = ", [a, n]" if rng.random() < .6 else ", held"
        if kind == "chain":
            extra = rng.choice([", held", ", Node.new(a, held)", ", Node.new(n, nil)", ", Node.new(b, held)"])
        if kind == "struct":
            made = rng.choice(["self", f"S{k}.new(@x &+ {value(rng)}, a)", f"S{k}.new(b, @y ^ n)"])
            return f"{made}.go({n}, {a}, {b})"
        return f"{name}({n}, {a}, {b}{extra})"

    branches = []
    for _ in range(rng.randint(2, 4)):
        form = rng.choice(["tail", "tail", "join", "join", "drop", "read", "twice", "before"])
        if kind in ("pair", "maybe", "bool"):
            form = rng.choice(["tail", "tail", "drop", "rebuild" if kind == "pair" else "tail"])
        if kind == "nil":
            form = rng.choice(["tail", "before", "after"])
        if form == "tail":
            text = call()
            if kind == "bool":
                text = rng.choice([text, f"a > {value(rng)} && {text}", f"b < {value(rng)} || {text}"])
                if tested and rng.random() < .6:
                    other = f"b != {value(rng)}"
                    text = rng.choice([f"{call()} {tested} a > {value(rng)}", f"{call()} {tested} a > {value(rng)} {tested} {other}",
                                       f"r = {call()}\n    if r\n      {'a > ' + value(rng) if tested == '&&' else 'true'}\n    else\n      {'false' if tested == '&&' else other}\n    end"])
                    if rng.random() < .1:
                        # An answer that is neither: no loop.
                        text = f"r = {call()}\n    r ? a > {value(rng)} : {other}"
                        deep = False
                    elif rng.random() < .25:
                        # The answer read where it is joined: behind an `if`, or at the top of a loop.
                        more = f"a != {value(rng)}"
                        yes, no = (f"{more} && r", "false") if tested == "&&" else ("true", f"{more} && !r")
                        text = f"r = n > {rng.randint(1, 4)} ? {call()} : b > {value(rng)}\n    if r\n      {yes}\n    else\n      {no}\n    end"
                    elif rng.random() < .25:
                        yes, no = (f"r && a != {value(rng)}", "false") if tested == "&&" else ("true", f"r || a != {value(rng)}")
                        text = (f"r = false\n    started = false\n    while true\n      if r\n        return {yes}\n      elsif started\n        return {no}\n"
                                f"      end\n      started = true\n      r = {call()}\n    end\n    a < b")
        elif form == "join":
            op = join if rng.random() < .85 else rng.choice(JOINS + ["&-"])
            term = value(rng)
            text = rng.choice([f"{term} {op} {call()}", f"({call()}) {op} {term}", f"({call()} {op} {term}) {op} b"])
            if op != join or kind == "closure":
                deep = False
        elif form == "drop":
            after = {"int": value(rng), "narrow": "((a ^ n) & 1023_i64).to_i32", "struct": value(rng), "held": "held[0]", "chain": "held.v", "closure": value(rng),
                     "pair": f"{{{value(rng)}, {value(rng)}}}", "maybe": rng.choice(["nil", value(rng)]), "bool": f"a > {value(rng)}"}
            text = f"{call()}\n    {after.get(kind, 'nil')}"
            if kind in ("held", "closure", "chain"):
                deep = False
        elif form == "rebuild":
            text = f"r = {call()}\n    {{r[0], r[1]}}" if rng.random() < .7 else f"r = {call()}\n    {{r[1], r[0]}}"
            if "r[1], r[0]" in text:
                deep = False
        elif form == "read":
            read = "@x" if kind == "struct" else ("held[0]" if kind == "held" else ("held.v" if kind == "chain" else "Log.at(0)"))
            text = f"({call()}) &+ {read}" + (".to_i32" if kind == "narrow" else "")
            deep = False
        elif form == "twice":
            text = f"if n < 12\n      ({call('n &- 1')}) {join} ({call('n &- 1')})\n    else\n      {call()}\n    end"
        elif form == "before":
            text = f"Log.add({value(rng)})\n    {call()}"
        elif form == "after":
            text = f"{call()}\n    Log.add({value(rng)})"
            deep = False
        if kind == "narrow" and form == "join":
            text = f"((a ^ n) & 1023_i64).to_i32 {join} {call()}"
        if rng.random() < .06 and form in ("tail", "join"):
            text = f"defer Log.add({value(rng)})\n    {text}"
            deep = False
        branches.append(text)

    base = {"int": value(rng), "narrow": "((a &+ b) & 1023_i64).to_i32", "pair": f"{{{value(rng)}, {value(rng)}}}",
            "maybe": rng.choice(["nil", value(rng)]), "nil": "nil", "bool": f"a < b", "struct": "@x &+ @y &+ a",
            "held": "held[0] &+ held[1] &+ a", "chain": "held.sum", "closure": value(rng)}[kind]
    result = {"int": "Int64", "narrow": "Int32", "pair": "{Int64, Int64}", "maybe": "Int64 | Nil", "nil": "Nil", "bool": "Bool",
              "struct": "Int64", "held": "Int64", "chain": "Int64", "closure": "Int64"}[kind]
    ways = len(branches)
    arms = []
    for n, text in enumerate(branches):
        arms.append(f"  {'if' if n == 0 else 'elsif'} (n &+ b) % {ways} == {n}\n    {text}" if n < ways - 1 else f"  else\n    {text}")
    body = "\n".join(arms) + "\n  end"
    if kind == "nil":
        body = f"  return Log.add({value(rng)}) if n <= 0\n" + body
    else:
        body = f"  return {base} if n <= 0\n" + body
    if kind == "closure":
        body = "  seen = -> { a &+ n }\n  a = seen.call\n" + body
    held = {"held": ", held : Array(Int64)", "chain": ", held : Node"}.get(kind, "")
    parameters = f"(n : Int64, a : Int64, b : Int64{held}) : {result}"
    if kind == "struct":
        source = (f"struct S{k}\n  def initialize(@x : Int64, @y : Int64)\n  end\n\n"
                  f"  def go{parameters}\n{body}\n  end\nend\n")
    else:
        source = f"def {name}{parameters}\n{body}\nend\n"
    start = f"S{k}.new(3_i64, 5_i64).go(" if kind == "struct" else f"{name}("
    more = {"held": ", [1_i64, 2_i64]", "chain": ", Node.new(1_i64, nil)"}.get(kind, "")
    return source, start, more, deep


def extras(rng):
    """The types of the parameters a function of a cycle takes beyond the three every one takes."""
    return rng.choice([[], [], ["Int64"], ["Int64"] * rng.randint(2, 7), ["Float64"] * rng.randint(1, 10),
                       [rng.choice(["Int64", "Float64"]) for _ in range(rng.randint(2, 9))]])


def cycle(rng, k, windows=False):
    """Functions that call each other: as `function` returns it, `start` calling the first of them."""
    count = rng.choice([2, 2, 3])
    kind = rng.choice(["int", "int", "int", "pair", "wide", "maybe", "union", "bool", "nil", "narrow"])
    method = rng.random() < .25
    pointer = rng.random() < .15
    same = rng.random() < .6
    shared = extras(rng)
    signatures = [shared if same else extras(rng) for _ in range(count)]
    # Beyond the registers a jump hands over only what arrived in as many places.
    deep = same or all(len(s) <= 1 and "Float64" not in s for s in signatures)
    if windows and not same:
        # Four argument registers and not six: the words a signature leaves on the stack, a result in memory's address
        # among them, must be as many in every function of the cycle for each jump round it to have the room.
        ahead = 3 + method + pointer + (kind in ("pair", "wide", "maybe", "union"))
        deep = deep and len({max(0, ahead + len(s) - 4) for s in signatures}) == 1
    names = [f"f{k}_{i}" for i in range(count)]
    result = {"int": "Int64", "pair": "{Int64, Int64}", "wide": "{" + ", ".join(["Int64"] * WIDE) + "}", "maybe": "Int64 | Nil",
              "union": "Int64 | String", "bool": "Bool", "nil": "Nil", "narrow": "Int32"}[kind]

    def number(own):
        ints = ["a", "b", "n"] + [f"x{i}" for i, t in enumerate(own) if t == "Int64"] + (["p.value"] if pointer else [])
        a, b = rng.choice(ints), rng.choice(ints + [str(rng.randint(1, 1000)) + "_i64"])
        return rng.choice([a, f"({a} &+ {b})", f"({a} ^ {b})", f"({a} &- {b})", f"({a} &* 3_i64 &+ {b})"])

    def passed(own, type_):
        """An argument of `type_`: one of the caller's own, in any order, or a new one."""
        had = [f"x{i}" for i, t in enumerate(own) if t == type_]
        if had and rng.random() < .8:
            return rng.choice(had)
        if type_ == "Float64":
            return rng.choice(had + ["1.5", "-2.0", "0.25"])
        return number(own)

    def call(own, to=None, ahead=None):
        j = rng.randrange(count) if to is None else to
        args = ["n &- 1", number(own), number(own)] + [passed(own, t) for t in signatures[j]]
        if pointer:
            args.append(ahead or "p")
        return f"{names[j]}({', '.join(args)})"

    bodies = []
    for i, own in enumerate(signatures):
        floats = " + ".join(f"x{j} * {j + 1}.0" for j, t in enumerate(own) if t == "Float64") or "0.0"
        total = " &+ ".join(["a", "b &* 3_i64"] + [f"x{j} &* {2 * j + 5}_i64" for j, t in enumerate(own) if t == "Int64"]
                            + [f"({floats}).to_i64"] + (["p.value &* 1000003_i64"] if pointer else []))
        base = {"int": total, "pair": f"{{{total}, a}}", "wide": f"{{{total}, a, b, n, {number(own)}, a, b, n, {number(own)}, {total}}}",
                "maybe": rng.choice(["nil", total]), "union": rng.choice(['"base"', total]), "bool": f"({total}) & 1_i64 == 0_i64",
                "nil": f"Log.add({total})", "narrow": f"(({total}) & 1023_i64).to_i32"}[kind]
        branches = []
        for w in range(rng.randint(2, 4)):
            # The first branch of each calls the next one, so that they are one cycle.
            to = (i + 1) % count if w == 0 else None
            form = rng.choice(["tail"] * 8 + ["before", "drop", "join", "slot", "rebuild"])
            text = call(own, to)
            if form == "before":
                text = f"Log.add({number(own)})\n    {text}"
            elif form == "drop":
                text = f"{text}\n    {base}"
                deep = False
            elif form == "join" and kind in ("int", "bool"):
                text = f"{number(own)} &+ {text}" if kind == "int" else f"{text} {rng.choice(['&&', '||'])} a > {number(own)}"
                deep = False
            elif form == "slot" and pointer:
                text = f"y = {number(own)}\n    {call(own, to, 'pointerof(y)')}"
                deep = False
            elif form == "rebuild" and kind in ("pair", "wide"):
                parts = list(range(2 if kind == "pair" else WIDE))
                if rng.random() < .2:
                    rng.shuffle(parts)
                    deep = False
                text = f"r = {text}\n    {{{', '.join(f'r[{p}]' for p in parts)}}}"
            branches.append(text)
        ways = len(branches)
        arms = "\n".join(f"  {'if' if w == 0 else 'elsif'} (n &+ b) % {ways} == {w}\n    {text}" if w < ways - 1 else f"  else\n    {text}"
                         for w, text in enumerate(branches))
        parameters = ["n : Int64", "a : Int64", "b : Int64"] + [f"x{j} : {t}" for j, t in enumerate(own)] + (["p : Pointer(Int64)"] if pointer else [])
        bodies.append(f"def {names[i]}({', '.join(parameters)}) : {result}\n  return {base} if n <= 0\n{arms}\n  end\nend\n")

    first = [f"{101 + j}_i64" if t == "Int64" else f"{j}.5" for j, t in enumerate(signatures[0])]
    more = "".join(f", {v}" for v in first) + (f", pointerof(z{k})" if pointer else "")
    head = f"z{k} = 7_i64\n  " if pointer else ""
    if method:
        source = f"class C{k}\n  def initialize(@q : Int64)\n  end\n\n" + "\n".join(bodies) + "end\n"
        start = f"C{k}.new(9_i64).{names[0]}("
    else:
        source = "\n".join(bodies)
        start = f"{names[0]}("
    return source, start, more, deep, head


def program(seeds, windows=False):
    sources, runs, deeps = [], [], []
    for seed in seeds:
        rng = random.Random(seed)
        if seed % 3 == 2:
            source, start, more, deep, ready = cycle(rng, seed, windows)
            if ready:
                runs.append(f"  {ready.strip()}")
        else:
            source, start, more, deep = function(rng, seed)
            ready = ""
        sources.append(source)
        for n in (0, 1, 2, 3, 7, 11, 23):
            a, b = rng.randint(-50, 50), rng.randint(0, 50)
            runs.append(f"  Log.add({seed}_i64)\n  puts \"{seed} {n}: #{{{start}{n}_i64, {a}_i64, {b}_i64{more})}} #{{Log.sum}}\"")
        if deep:
            deeps.append((seed, f"  {ready}puts \"{seed} deep: #{{{start}{DEEP}_i64, 3_i64, 4_i64{more})}}\""))
    head = ("@[Unsafe(\"the cycles pass the address of a frame slot\")]\nmodule Log\n  @@all = [0_i64]\n\n  def self.add(v : Int64) : Nil\n    @@all[0] = @@all[0] &* 31 &+ v\n  end\n\n"
            "  def self.sum : Int64\n    @@all[0]\n  end\n\n  def self.at(i : Int32) : Int64\n    @@all[i] & 7\n  end\nend\n\n")
    head += ("class Node\n  getter v : Int64\n  getter up : Node?\n\n  def initialize(@v : Int64, @up : Node?)\n  end\n\n"
             "  def sum : Int64\n    s = 0_i64\n    x : Node? = self\n    i = 0\n    while i < 8\n      if y = x\n        s = s &* 31 &+ y.v\n"
             "        x = y.up\n      end\n      i &+= 1\n    end\n    s\n  end\nend\n\n")
    deep_part = "".join(f"if Program.args[0] == \"{seed}\"\n{line}\nend\n" for seed, line in deeps)
    main = "def small : Nil\n" + "\n".join(runs) + "\nend\n\nif Program.args.empty?\n  small\nelse\n" + deep_part + "end\n"
    return head + "\n".join(sources) + "\n" + main, [seed for seed, _ in deeps]


def main():
    tool, target, first, last = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
    wrong = looped = 0
    env = dict(os.environ, IYI_VERIFY_PASSES="1")
    with tempfile.TemporaryDirectory() as work:
        for start in range(first, last, PER_PROGRAM):
            seeds = range(start, min(last, start + PER_PROGRAM))
            text, deeps = program(seeds, "windows" in target)
            path = Path(work) / "flow.iyi"
            path.write_text(text, encoding="utf-8", newline="\n")
            binaries = []
            for tier in ([], ["--release"]):
                binary = str(Path(work) / ("release.exe" if tier else "plain.exe"))
                made = subprocess.run([tool, str(path), "-o", binary, "--pipeline", "typed", "--prelude", "--target", target] + tier,
                                      capture_output=True, text=True, encoding="utf-8", env=env if tier else None)
                if made.returncode != 0:
                    print(f"seeds {start} to {seeds[-1]}: {(made.stdout + made.stderr).strip()[-600:]}")
                    break
                binaries.append(binary)
            if len(binaries) != 2:
                wrong += 1
                continue
            plain, release = [subprocess.run([b], capture_output=True, timeout=120) for b in binaries]
            if (plain.stdout, plain.returncode) != (release.stdout, release.returncode):
                differing = [(x, y) for x, y in zip(plain.stdout.splitlines(), release.stdout.splitlines()) if x != y][:2]
                print(f"seeds {start} to {seeds[-1]}: differ, exits {plain.returncode} {release.returncode}: {differing}")
                print(release.stderr.decode("utf-8", "replace")[-300:])
                wrong += 1
                continue
            if plain.returncode != 0:
                print(f"seeds {start} to {seeds[-1]}: both exit {plain.returncode}: {plain.stderr.decode('utf-8', 'replace')[-300:]}")
                wrong += 1
                continue
            for seed in deeps:
                ran = subprocess.run([binaries[1], str(seed)], capture_output=True, timeout=120)
                if ran.returncode != 0:
                    print(f"seed {seed}: {DEEP} rounds exit {ran.returncode}: {ran.stderr.decode('utf-8', 'replace')[-200:]}")
                    wrong += 1
                else:
                    looped += 1
    print(f"tailrec: {last - first} functions, {looped} run {DEEP} rounds, {wrong} wrong")
    return 1 if wrong or not looped else 0


if __name__ == "__main__":
    sys.exit(main())
