#!/usr/bin/env python3
"""native_asm_gen: random right programs whose values live over an `asm` that writes the registers it names.

usage: native_asm_gen.py x86_64|aarch64 SEED FUNCTIONS > program.iyi

Every function computes values from its parameters, runs one `asm` (in a loop or not) and prints its outputs, the
values and the parameters. The template first writes each register the statement names as a clobber and then makes each
output of the inputs, so a value left in such a register, an input reloaded through one, an output in an input's place
or a name of the wrong size shows in what is printed. Operands are of the allocator's choice, in a named register (by
any of its names), tied, constant, and of the other register file. Every output is written early (`=&`), and the
registers a statement asks for fit the processor, so a program is right whatever the compiler chooses. bench/
native_release_diff_exercise.sh runs some at every tier against the hosted compiler's build.
"""
import random
import sys

TYPES = {"i64": "Int64", "u64": "UInt64", "i32": "Int32", "i16": "Int16", "u8": "UInt8", "f64": "Float64", "f32": "Float32"}
BITS = {"i64": 64, "u64": 64, "i32": 32, "i16": 16, "u8": 8, "f64": 64, "f32": 32}


class Amd64:
    general = ["rax", "rcx", "rdx", "rbx", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15"]
    vector = ["xmm%d" % n for n in range(16)]
    vector_letter = "x"
    separators = ["\\n", "; ", "\\n  "]
    narrow = {"rax": ("eax", "ax", "al"), "rcx": ("ecx", "cx", "cl"), "rdx": ("edx", "dx", "dl"),
              "rbx": ("ebx", "bx", "bl"), "rsi": ("esi", "si", "sil"), "rdi": ("edi", "di", "dil")}
    letters = {64: "", 32: "k", 16: "w", 8: "b"}
    suffixes = {64: "q", 32: "l", 16: "w", 8: "b"}

    def other_name(self, rng, reg, kind):
        if reg.startswith("xmm"):
            return reg
        return rng.choice(self.narrow.get(reg) or (reg + "d", reg + "w", reg + "b"))

    def vector_name(self, reg, kind):
        return reg

    def scribble(self, rng, reg):
        if reg.startswith("xmm"):
            return rng.choice(["pcmpeqb", "pxor"]) + " %%%s, %%%s" % (reg, reg)
        return "movq $$%d, %%%s" % (rng.randint(1, 2**31 - 1), reg)

    def clear(self, vector, n):
        return "pxor $%d, $%d" % (n, n) if vector else "xorl ${%d:k}, ${%d:k}" % (n, n)

    def add_float(self, out, n):
        return "addsd $%d, $%d" % (n, out)

    def add_constant(self, out, n):
        return "addq $%d, ${%d:q}" % (n, out)

    def mix(self, rng, out, kind, n, bits):
        letter = self.letters[BITS[kind]] or "q"
        return "%s%s ${%d:%s}, $%d" % (rng.choice(["add", "xor", "sub"]), self.suffixes[BITS[kind]], n, letter, out)


class Aarch64:
    general = ["x%d" % n for n in list(range(16)) + list(range(19, 29))]
    vector = ["v%d" % n for n in range(32)]
    vector_letter = "w"
    # `;` starts a comment on Darwin.
    separators = ["\\n", "\\n  "]

    def other_name(self, rng, reg, kind):
        if reg.startswith("v"):
            return rng.choice("dqs") + reg[1:]
        # `{w3}` holds 32 bits of a wider operand.
        return reg if kind and BITS[kind] == 64 else "w" + reg[1:]

    def vector_name(self, reg, kind):
        return ("s" if BITS[kind] == 32 else "d") + reg[1:]

    def scribble(self, rng, reg):
        if reg.startswith("v"):
            return "movi %s.16b, #%d" % (reg, rng.randint(1, 255))
        return "mov %s, #%d" % (reg, rng.randint(1, 65535))

    def clear(self, vector, n):
        return "movi ${%d:d}, #0" % n if vector else "mov $%d, #0" % n

    def add_float(self, out, n):
        return "fadd ${%d:d}, ${%d:d}, ${%d:d}" % (out, out, n)

    def add_constant(self, out, n):
        return "add $%d, $%d, #$%d" % (out, out, n)

    def mix(self, rng, out, kind, n, bits):
        name = "$%d" if BITS[kind] == 64 or rng.random() < 0.5 else "${%d:w}"
        op = rng.choice(["add", "eor", "sub"])
        return "%s %s, %s, %s" % (op, name % out, name % out, name % n)


def literal(rng, kind):
    if kind[0] == "f":
        return "%d.%s%s" % (rng.randint(-99, 99), rng.choice(["0", "5", "25"]), "_f32" if kind == "f32" else "")
    top = {"i64": 2**62, "u64": 2**62, "i32": 2**30, "i16": 2**14, "u8": 255}[kind]
    low = 0 if kind[0] == "u" else -top
    return "%d_%s" % (rng.choice([rng.randint(low, top), rng.randint(0, 100)]), kind)


def value_of(rng, n, kind, source):
    """An expression of `kind` that no conversion refuses."""
    name, of = source
    if kind == "f64":
        if of[0] == "f":
            return "(%s * %d.5%s).to_f64 + %d.25" % (name, rng.randint(1, 9), "_f32" if of == "f32" else "", n)
        return "(%s%s).to_f64 * %d.5" % (name, "" if of == "u8" else " & 1023_" + of, rng.randint(1, 9))
    if of[0] == "f":
        return "(%s > 10.0 ? %d_%s : %d_%s)" % (name, rng.randint(2, 99), kind, n, kind)
    if of != kind:
        name = "(%s%s).to_%s" % (name, "" if of == "u8" else " & 4095_" + of, kind)
    return "(%s &* %d_%s &+ %d_%s)" % (name, rng.randint(2, 99), kind, n, kind)


def function(rng, cpu, k):
    lines = []
    heavy = rng.random() < 0.3  # more floats than registers, most operands in named vector registers
    params = [rng.choice(["i64", "i64", "i32", "f64", "f32", "u8", "i16", "u64"]) for _ in range(rng.randint(1, 6))]
    values = [("p%d" % i, t) for i, t in enumerate(params)]
    lines.append("@[NoInline]")
    lines.append("def f%d(%s) : Nil" % (k, ", ".join("p%d : %s" % (i, TYPES[t]) for i, t in enumerate(params))))
    for n in range(rng.choice([18, 24, 34] if heavy else [0, 2, 5, 9, 14, 20])):
        kind = rng.choice(["f64", "f64", "f64", "i64"] if heavy else ["i64", "i64", "f64", "i32"])
        lines.append("  v%d = %s" % (n, value_of(rng, n, kind, rng.choice(values))))
        values.append(("v%d" % n, kind))
    text = rng.random() < 0.4
    if text:
        lines.append('  s = "text #{p0}"')
    loop = rng.random() < 0.35
    indent = "    " if loop else "  "
    if loop:
        lines += ["  turn = 0", "  while turn < 3"]

    # What is left of each file for this statement: a register named here is taken, one the allocator picks is counted.
    general = rng.sample(cpu.general, len(cpu.general) - 1)
    vector = rng.sample(cpu.vector, len(cpu.vector) - 2)

    def place(kind, wants_vector, named, early):
        pool = vector if wants_vector else general
        if not pool:
            return None
        reg = pool.pop()
        if not named:
            return early + (cpu.vector_letter if wants_vector else "r")
        if wants_vector:
            name = cpu.vector_name(reg, kind)
        else:
            name = cpu.other_name(rng, reg, kind) if rng.random() < 0.3 else reg
        return "%s{%s}" % (early, name)

    outs = []  # (variable, type, constraint, in a vector register)
    for n in range(rng.choice([0, 1, 1, 2, 3])):
        kind = rng.choice(["i64", "i64", "i32", "f64", "i16", "u8"])
        outs.append(("o%d_%d" % (k, n), kind, place(kind, kind == "f64", rng.random() < 0.35, "=&"), kind == "f64"))
    ins = []  # (expression, type, constraint, in a vector register or None for a constant)
    tied = {}
    count = rng.randint(4, 12) if heavy else rng.choice([1, 2, 3, 3, 5, 7] if outs else [1, 2])
    for _ in range(count):
        roll = rng.random()
        if roll < 0.12:
            ins.append(("%d_i64" % rng.randint(1, 100), "i64", "i", None))
            continue
        name, kind = rng.choice(values)
        same = [n for n, o in enumerate(outs) if o[1] == kind and n not in tied]
        if roll < 0.3 and same:
            n = rng.choice(same)
            tied[n] = len(ins)
            ins.append((name, kind, str(n), outs[n][3]))
            continue
        wants_vector = kind[0] == "f"
        if rng.random() < 0.15 and BITS[kind] >= 32:
            wants_vector = not wants_vector
        constraint = place(kind, wants_vector, rng.random() < (0.6 if heavy else 0.35), "")
        if constraint:
            ins.append((name, kind, constraint, wants_vector))
    clobbers = []
    for _ in range(rng.choice([0, 1, 3, 6, 9])):
        pool = rng.choice([general, general, vector])
        if pool:
            clobbers.append(pool.pop())

    body = [cpu.scribble(rng, reg) for reg in clobbers]
    for n, (_, kind, _, in_vector) in enumerate(outs):
        if n not in tied:
            body.append(cpu.clear(in_vector, n))
        for i, (_, of, constraint, source_vector) in enumerate(ins):
            at = len(outs) + i
            if constraint.isdigit():
                continue
            if source_vector is None:
                if not in_vector:
                    body.append(cpu.add_constant(n, at))
            elif in_vector:
                if source_vector and of == "f64":
                    body.append(cpu.add_float(n, at))
            elif not source_vector and (BITS[of] >= BITS[kind] or BITS[of] == 32) and rng.random() < 0.8:
                body.append(cpu.mix(rng, n, kind, at, BITS[of]))
    for name, kind, _, _ in outs:
        lines.append("%s%s = %s" % (indent, name, literal(rng, kind)))
    names = [cpu.other_name(rng, reg, None) if rng.random() < 0.3 else reg for reg in clobbers] + ["cc"]
    if rng.random() < 0.3:
        names.append("memory")
    lines.append('%sasm("%s" : %s : %s : %s : "volatile")' % (
        indent, rng.choice(cpu.separators).join(body or ["nop"]),
        ", ".join('"%s"(%s)' % (c, name) for name, _, c, _ in outs),
        ", ".join('"%s"(%s)' % (c, name) for name, _, c, _ in ins),
        ", ".join('"%s"' % name for name in names)))
    lines += ["%sputs %s" % (indent, name) for name, _, _, _ in outs]
    if loop:
        lines += ["    turn &+= 1", "  end"]
    if text:
        lines += ['  t = "more #{p0} #{s}"', "  puts t", "  puts s"]
    lines += ["  puts %s" % name for name, _ in values] + ["end", ""]
    calls = ["f%d(%s)" % (k, ", ".join(literal(rng, t) for t in params)) for _ in range(2)]
    return lines, calls


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ("x86_64", "aarch64"):
        sys.exit(__doc__)
    cpu = Amd64() if sys.argv[1] == "x86_64" else Aarch64()
    rng = random.Random(int(sys.argv[2]))
    out = ['@[Unsafe("the program holds inline asm")]', "module asm_generated", "", "import std/int", "import std/float", ""]
    calls = []
    for k in range(int(sys.argv[3])):
        lines, more = function(rng, cpu, k)
        out += lines
        calls += more
    sys.stdout.write("\n".join(out + calls) + "\n")


main()
