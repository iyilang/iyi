#!/usr/bin/env python3
"""stack_share_flow.py DRIVER FIRST COUNT [FAULTS]: checks that nobody can tell which allocas share a frame slot.

Random functions over a few allocas of 8 to 400 bytes. They write a whole slot or a part of it, copy one onto another, onto a part
of it or onto itself, read and write words at known and unknown places, choose an address by a select or a phi, swap addresses
from one turn of a loop to the next, return early, and now and then give an address away. An interpreter runs each before
and after the `stack-share` pass with four sets of arguments.

A function reads a slot only where every way to the read has written all of it, so its answer never depends on bytes nothing
wrote. A fault is another answer after the pass, a read of bytes nothing wrote, or an access outside a slot. FAULTS (1 unless
given) is how many are found before the search ends.
"""
import os
import random
import re
import subprocess
import sys
import tempfile

HEADER = """; iyi-ir 1
source_filename = "stack_share_flow"
target triple = "x86_64-unknown-linux-gnu"
target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
declare void @take(ptr)
"""
ARGUMENTS = ((0, 0, 0, 5), (1, 1, 0, 9), (2, 0, 1, 2), (3, 1, 1, 77))
PER_MODULE = 100
FUEL = 60000
MASK = (1 << 64) - 1


class Address:
    """A pointer to the front of one of some slots, with the words every one of them has."""

    def __init__(self, name, words, slots):
        self.name = name
        self.words = words
        self.slots = slots


class Writer:
    """One random function. `live` is the set of slots every way here has written whole."""

    def __init__(self, seed):
        self.random = random.Random(seed)
        self.lines = []
        self.count = 0
        self.block = "entry"
        self.sum = "%acc0"
        self.chosen = []  # addresses a phi made
        slots = self.random.randint(2, 7)
        wide = self.random.random() < 0.3
        self.words = [self.random.choice([25, 32, 33, 48, 64, 65, 75, 100] if wide else [2, 4, 8, 16, 16, 33, 48]) for _ in range(slots)]
        if self.random.random() < 0.6:
            self.words = [self.words[0] if self.random.random() < 0.7 else words for words in self.words]
        self.given = self.random.randrange(slots) if self.random.random() < 0.15 else None

    def fresh(self, letter="v"):
        self.count += 1
        return f"%{letter}{self.count}"

    def add(self, text):
        self.lines.append("  " + text)

    def start(self, label):
        self.lines.append(label + ":")
        self.block = label

    def slot(self, k):
        return Address(f"%s{k}", self.words[k], {k})

    def condition(self):
        if self.random.random() < 0.4:
            return self.random.choice(["%c0", "%c1"])
        part, answer = self.fresh("b"), self.fresh("b")
        self.add(f"{part} = and i64 {self.random.choice(['%k', self.sum])}, {self.random.choice([1, 2, 4])}")
        self.add(f"{answer} = icmp eq i64 {part}, 0")
        return answer

    def address(self, among):
        among = sorted(among)
        if not among:
            return None
        first = self.random.choice(among)
        way = self.random.random()
        if way < 0.55 or len(among) < 2:
            return self.slot(first)
        if way < 0.8 or not self.chosen:
            second = self.random.choice(among)
            name = self.fresh("p")
            self.add(f"{name} = select i1 {self.condition()}, ptr %s{first}, ptr %s{second}")
            return Address(name, min(self.words[first], self.words[second]), {first, second})
        chosen = self.random.choice(self.chosen)
        return chosen if chosen.slots <= set(among) else self.slot(first)

    def inside(self, address, words):
        """A pointer at or behind the address, with room for `words` behind it."""
        room = address.words - words
        if room <= 0 or self.random.random() < 0.35:
            return address.name
        name = self.fresh("p")
        if self.random.random() < 0.3 and room >= 3:
            self.add(f"{name} = getelementptr inbounds i32, ptr {address.name}, i64 %k")
            return name
        offset = self.random.randint(0, room)
        if self.random.random() < 0.5:
            self.add(f"{name} = getelementptr inbounds i8, ptr {address.name}, i64 {4 * offset}")
        else:
            self.add(f"{name} = getelementptr inbounds i32, ptr {address.name}, i64 {offset}")
        return name

    def read(self, address):
        word, wide, scaled, total = self.fresh(), self.fresh(), self.fresh(), self.fresh()
        self.add(f"{word} = load i32, ptr {self.inside(address, 1)}, align 4")
        self.add(f"{wide} = sext i32 {word} to i64")
        self.add(f"{scaled} = mul i64 {self.sum}, 31")
        self.add(f"{total} = add i64 {scaled}, {wide}")
        self.sum = total

    def fill(self, pointer, words):
        self.add(f"intrinsic llvm.memset.p0.i64(ptr {pointer}, i8 {self.random.randint(1, 99)}, i64 {4 * words}, i1 false)")

    def copy(self, to, source, words, kind="memmove"):
        self.add(f"intrinsic llvm.{kind}.p0.p0.i64(ptr {to}, ptr {source}, i64 {4 * words}, i1 false)")

    def step(self, live, depth):
        way = self.random.random()
        every = range(len(self.words))
        if way < 0.12:
            k = self.random.randrange(len(self.words))
            self.fill(f"%s{k}", self.words[k])
            live.add(k)
        elif way < 0.18:
            address = self.address(every)
            words = self.random.randint(1, address.words)
            self.fill(self.inside(address, words), words)
        elif way < 0.28:
            address = self.address(every)
            value = str(self.random.randint(1, 1000))
            if self.random.random() < 0.5:
                value = self.fresh()
                self.add(f"{value} = trunc i64 {self.sum} to i32")
            self.add(f"store i32 {value}, ptr {self.inside(address, 1)}, align 4")
        elif way < 0.48:
            address = self.address(live)
            if address:
                self.read(address)
        elif way < 0.68:
            address = self.address(live)
            if address:
                onto_itself = self.random.random() < 0.3
                k = self.random.choice(sorted(address.slots)) if onto_itself else self.random.randrange(len(self.words))
                if self.words[k] <= address.words:
                    self.copy(f"%s{k}", address.name, self.words[k], self.random.choice(["memcpy", "memmove"]))
                    live.add(k)
        elif way < 0.78:
            source = self.address(live)
            if source:
                to = self.address(every)
                words = self.random.randint(1, min(source.words, to.words))
                start = self.inside(source, words)
                self.copy(self.inside(to, words), start, words)
        elif way < 0.82 and self.given is not None:
            self.add(f"call void (ptr) @take(ptr %s{self.given})")
            live.add(self.given)
        elif way < 0.92 and depth > 0:
            self.branch(live, depth)
        elif depth > 0:
            self.loop(live, depth)

    def steps(self, live, depth, count):
        for _ in range(count):
            self.step(live, depth)

    def branch(self, live, depth):
        condition = self.condition()
        self.count += 1
        k = self.count
        self.add(f"br i1 {condition}, label %then{k}, label %else{k}")
        total, chosen = self.sum, list(self.chosen)
        leaves = self.random.random() < 0.15
        ways = []
        for label in (f"then{k}", f"else{k}"):
            self.start(label)
            self.sum, self.chosen = total, list(chosen)
            written = set(live)
            self.steps(written, depth - 1, self.random.randint(0, 4))
            if leaves and not ways and label.startswith("then"):
                self.add(f"ret i64 {self.sum}")
                continue
            ways.append((self.block, written, self.sum))
            self.add(f"br label %join{k}")
        self.start(f"join{k}")
        self.chosen = chosen
        self.sum = self.fresh()
        self.add(f"{self.sum} = phi i64 " + ", ".join(f"[ {way[2]}, label %{way[0]} ]" for way in ways))
        if self.random.random() < 0.5:
            name = self.fresh("p")
            picks = [self.random.randrange(len(self.words)) for _ in ways]
            self.add(f"{name} = phi ptr " + ", ".join(f"[ %s{pick}, label %{way[0]} ]" for pick, way in zip(picks, ways)))
            self.chosen.append(Address(name, min(self.words[pick] for pick in picks), set(picks)))
        live.clear()
        live.update(set.intersection(*[way[1] for way in ways]))

    def loop(self, live, depth):
        self.count += 1
        k = self.count
        before, total, chosen = self.block, self.sum, list(self.chosen)
        self.add(f"br label %loop{k}")
        self.start(f"loop{k}")
        head = len(self.lines)
        self.sum = around = self.fresh()
        swapped = None
        if self.random.random() < 0.5:
            one, two = self.random.sample(range(len(self.words)), 2)
            swapped = (self.fresh("p"), self.fresh("p"), one, two)
            for name in swapped[:2]:
                self.chosen.append(Address(name, min(self.words[one], self.words[two]), {one, two}))
        self.steps(live, depth - 1, self.random.randint(1, 5))
        turn, more = self.fresh("i"), self.fresh("b")
        self.add(f"{turn} = add i64 %i{k}, 1")
        self.add(f"{more} = icmp slt i64 {turn}, {self.random.choice(['2', '3', '%k'])}")
        self.add(f"br i1 {more}, label %loop{k}, label %done{k}")
        phis = [f"  %i{k} = phi i64 [ 0, label %{before} ], [ {turn}, label %{self.block} ]",
                f"  {around} = phi i64 [ {total}, label %{before} ], [ {self.sum}, label %{self.block} ]"]
        if swapped:
            phis.append(f"  {swapped[0]} = phi ptr [ %s{swapped[2]}, label %{before} ], [ {swapped[1]}, label %{self.block} ]")
            phis.append(f"  {swapped[1]} = phi ptr [ %s{swapped[3]}, label %{before} ], [ {swapped[0]}, label %{self.block} ]")
        self.lines[head:head] = phis
        self.chosen = chosen
        self.start(f"done{k}")

    def function(self, name):
        self.lines.append(f"define external i64 @{name}(i64 %k, i1 %c0, i1 %c1, i64 %acc0) {{")
        self.start("entry")
        for k, words in enumerate(self.words):
            self.add(f"%s{k} = alloca [{words} x i32], align {self.random.choice([4, 4, 8, 16])}")
        live = set()
        for k, words in enumerate(self.words):
            if self.random.random() < 0.35:
                self.fill(f"%s{k}", words)
                live.add(k)
        self.steps(live, 3, self.random.randint(6, 16))
        for k in sorted(live):
            if self.random.random() < 0.4:
                self.read(self.slot(k))
        self.add(f"ret i64 {self.sum}")
        self.lines.append("}")
        return "\n".join(self.lines)


VALUE = r"(%[\w.]+|-?\d+|true|false)"
FORMS = [
    ("alloca", r"alloca \[(\d+) x i32\], align (\d+)"),
    ("fill", rf"intrinsic llvm\.memset\.p0\.i64\(ptr {VALUE}, i8 {VALUE}, i64 {VALUE}, i1 false\)"),
    ("copy", rf"intrinsic llvm\.(memcpy|memmove)\.p0\.p0\.i64\(ptr {VALUE}, ptr {VALUE}, i64 {VALUE}, i1 false\)"),
    ("inside", rf"getelementptr inbounds (i8|i32), ptr {VALUE}, i(?:64|32) {VALUE}"),
    ("store", rf"store i32 {VALUE}, ptr {VALUE}, align \d+"),
    ("load", rf"load i32, ptr {VALUE}, align \d+"),
    ("sext", rf"sext i32 {VALUE} to i64"),
    ("trunc", rf"trunc i64 {VALUE} to i32"),
    ("mul", rf"mul i64 {VALUE}, {VALUE}"),
    ("add", rf"add i64 {VALUE}, {VALUE}"),
    ("and", rf"and i64 {VALUE}, {VALUE}"),
    ("eq", rf"icmp eq i64 {VALUE}, {VALUE}"),
    ("slt", rf"icmp slt i64 {VALUE}, {VALUE}"),
    ("select", rf"select i1 {VALUE}, ptr {VALUE}, ptr {VALUE}"),
    ("phi", r"phi (?:i64|ptr) (.*)"),
    ("fork", rf"br i1 {VALUE}, label %([\w.]+), label %([\w.]+)"),
    ("go", r"br label %([\w.]+)"),
    ("return", rf"ret i64 {VALUE}"),
    ("take", rf"call void .*@take\(ptr {VALUE}\)"),
]
FORMS = [(kind, re.compile(form + r"$")) for kind, form in FORMS]


class Function:
    def __init__(self, parameters):
        self.parameters = parameters
        self.code = []
        self.labels = {}

    def allocas(self):
        return sum(1 for kind, _, _ in self.code if kind == "alloca")


def instruction(text):
    name = None
    if " = " in text:
        name, text = text.split(" = ", 1)
    for kind, form in FORMS:
        match = form.match(text)
        if match:
            if kind == "phi":
                return kind, name, {block: value for value, block in re.findall(rf"\[ {VALUE}, label %([\w.]+) \]", match[1])}
            return kind, name, match.groups()
    sys.exit(f"stack_share_flow: an instruction this check does not know: {text}")


def functions(text):
    found = {}
    function = None
    for line in text.split("\n"):
        line = re.sub(r"align\(\d+\) ", "", line.strip())
        if line.startswith("define"):
            name, parameters = re.search(r"@([\w.]+)\((.*)\)", line).groups()
            function = found[name] = Function(re.findall(r"%[\w.]+", parameters))
        elif line == "}":
            function = None
        elif function and re.match(r"[\w.]+:$", line):
            function.labels[line[:-1]] = len(function.code)
            function.code.append(("label", line[:-1], None))
        elif function and line:
            function.code.append(instruction(line))
    return found


class Fault(Exception):
    pass


def signed(value, bits=64):
    return value - (1 << bits) if value >> (bits - 1) & 1 else value


class Machine:
    """Runs one function. A pointer is a slot and an offset, and a byte nothing wrote is None."""

    def __init__(self, function, arguments):
        self.function = function
        self.values = dict(zip(function.parameters, arguments))
        self.memory = []

    def value(self, text):
        if text.startswith("%"):
            return self.values[text]
        return int(text == "true") if text in ("true", "false") else int(text) & MASK

    def bytes_at(self, pointer, size):
        slot, offset = pointer
        if offset < 0 or offset + size > len(self.memory[slot]):
            raise Fault("an access outside a slot")
        return self.memory[slot][offset:offset + size]

    def write(self, pointer, data):
        self.bytes_at(pointer, len(data))
        slot, offset = pointer
        self.memory[slot][offset:offset + len(data)] = data

    def run(self):
        code, labels = self.function.code, self.function.labels
        at, block, before = 0, None, None
        for _ in range(FUEL):
            kind, name, parts = code[at]
            at += 1
            if kind == "label":
                before, block = block, name
                arrived = []
                while code[at][0] == "phi":
                    arrived.append((code[at][1], self.value(code[at][2][before])))
                    at += 1
                self.values.update(arrived)
            elif kind == "go":
                at = labels[parts[0]]
            elif kind == "fork":
                at = labels[parts[1] if self.value(parts[0]) else parts[2]]
            elif kind == "return":
                return self.value(parts[0])
            else:
                self.step(kind, name, parts)
        raise Fault("a function that does not end")

    def step(self, kind, name, parts):
        value = self.value
        if kind == "alloca":
            self.values[name] = (len(self.memory), 0)
            self.memory.append([None] * (4 * int(parts[0])))
        elif kind == "fill":
            self.write(value(parts[0]), [value(parts[1]) & 255] * value(parts[2]))
        elif kind == "copy":
            to, source, size = value(parts[1]), value(parts[2]), value(parts[3])
            if parts[0] == "memcpy" and to[0] == source[0] and 0 < abs(to[1] - source[1]) < size:
                raise Fault("a memcpy whose ranges overlap")
            self.write(to, self.bytes_at(source, size))
        elif kind == "inside":
            slot, offset = value(parts[1])
            self.values[name] = (slot, offset + (1 if parts[0] == "i8" else 4) * signed(value(parts[2])))
        elif kind == "store":
            self.write(value(parts[1]), list((value(parts[0]) & 0xffffffff).to_bytes(4, "little")))
        elif kind == "load":
            data = self.bytes_at(value(parts[0]), 4)
            if None in data:
                raise Fault("a read of bytes nothing wrote")
            self.values[name] = int.from_bytes(bytes(data), "little")
        elif kind == "sext":
            self.values[name] = signed(value(parts[0]) & 0xffffffff, 32) & MASK
        elif kind == "trunc":
            self.values[name] = value(parts[0]) & 0xffffffff
        elif kind == "mul":
            self.values[name] = value(parts[0]) * value(parts[1]) & MASK
        elif kind == "add":
            self.values[name] = value(parts[0]) + value(parts[1]) & MASK
        elif kind == "and":
            self.values[name] = value(parts[0]) & value(parts[1])
        elif kind == "eq":
            self.values[name] = int(value(parts[0]) == value(parts[1]))
        elif kind == "slt":
            self.values[name] = int(signed(value(parts[0])) < signed(value(parts[1])))
        elif kind == "select":
            self.values[name] = value(parts[1]) if value(parts[0]) else value(parts[2])
        elif kind == "take":
            slot = value(parts[0])[0]
            self.memory[slot] = [7] * len(self.memory[slot])


def difference(before, after):
    """What the pass changed in the function's answers, or None."""
    for arguments in ARGUMENTS:
        expected = Machine(before, arguments).run()
        try:
            answer = Machine(after, arguments).run()
        except Fault as fault:
            answer = str(fault)
        if answer != expected:
            return f"{arguments}: {expected} before the pass, {answer} after it"
    return None


def main():
    driver, first, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    most = int(sys.argv[4]) if len(sys.argv) > 4 else 1
    total = shared = faults = 0
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "module.ir")
        for start in range(first, first + count, PER_MODULE):
            sources = {f"f{seed}": Writer(seed).function(f"f{seed}") for seed in range(start, min(start + PER_MODULE, first + count))}
            text = HEADER + "\n".join(sources.values()) + "\n"
            with open(path, "w", newline="\n") as file:
                file.write(text)
            done = subprocess.run([driver, "run", "--verify-each", "stack-share", path], capture_output=True, text=True)
            if done.returncode:
                sys.exit(f"stack_share_flow: the pass ended with {done.returncode}: {(done.stdout + done.stderr)[-600:]}")
            before, after = functions(text), functions(done.stdout)
            for name in sources:
                total += 1
                shared += after[name].allocas() < before[name].allocas()
                told = difference(before[name], after[name])
                if told:
                    faults += 1
                    print(f"FAULT {name} {told}\n{sources[name]}")
                    if faults >= most:
                        break
            if faults >= most:
                break
    print(f"stack_share_flow: {total} functions, {shared} with a shared slot, {faults} faults")
    if total >= PER_MODULE and shared * 4 < total and not faults:
        sys.exit("stack_share_flow: fewer than a quarter share a slot, so little was checked")
    sys.exit(1 if faults else 0)


if __name__ == "__main__":
    main()
