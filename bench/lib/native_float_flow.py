#!/usr/bin/env python3
"""native_float_flow.py: the functions that native_code_flow.py --kind float checks.

Doubles and floats of every kind go through every operation the back end has for them: numbers of any size, the smallest ones that
are no longer normal, both zeros, both infinities and NaNs with a payload. Quotients and products take constants at and around the
powers of two, tests ask every order a compare of floats has, alone and two together, and there are more values alive at once than
registers. Results are compared bit for bit.

A NaN is told by its own bits wherever one operand alone can be one. Where two can, or where an operation makes one of numbers, the
result is one fixed NaN: which of the two an operation hands on, and the sign of a new one, is the processor's affair and not the
same on all of them.
"""
import struct

import native_code_flow as code

HEADER, OUTSIDE = code.HEADER + """%F = type { double, float, [5 x double], [6 x float] }
@shared = internal global %F zeroinitializer, align 8
""", code.OUTSIDE
sources = code.sources
# Two statements of the processor's own: one that rounds down, and one that adds one and writes over registers beside.
STATEMENTS = {
    "roundsd $$9, $1, $0": "frintm ${0:d}, ${1:d}",
    '"=x,x"': '"=w,w"',
    "movq $$7, %rbx\\0Amovq $$9, %rdx\\0Amovq %rbx, %xmm2\\0Amovq %rdx, %xmm5\\0Aaddq $$1, %rax": "mov x19, #7\\0Amov x2, #9\\0Afmov d2, x19\\0Afmov d5, x2\\0Aadd x0, x0, #1",
    '"={rax},{rax},~{rbx},~{rdx},~{xmm2},~{xmm5}"': '"={x0},{x0},~{x19},~{x2},~{d2},~{d5}"',
}


def for_target(text, target):
    if target in ("arm", "darwin"):
        for intel, arm in STATEMENTS.items():
            text = text.replace(intel, arm)
    return code.for_target(text, target)


ORDERS = ["oeq", "ogt", "oge", "olt", "ole", "one", "ord", "ueq", "ugt", "uge", "ult", "ule", "une", "uno"]
WIDE = {"double": (52, 1023, 64), "float": (23, 127, 32)}  # bits of the fraction, the exponent of 1.0, bits of the whole


def spelled(kind, number):
    """A constant's text: LLVM writes a float as the double it is equal to."""
    if kind == "float":
        value = struct.unpack("<f", struct.pack("<I", number))[0]
        if value != value:  # a payload keeps its place at the top of the fraction
            return f"0x{(number >> 31) << 63 | 0x7ff << 52 | (number & 0x7fffff) << 29:016X}"
        number = struct.unpack("<Q", struct.pack("<d", value))[0]
    return f"0x{number:016X}"


ROUND, _, WRITE_OVER, WRITTEN = STATEMENTS


class FloatFunction(code.Function):
    shuffle = True

    def number(self, kind, nan=False):
        """The bits of a constant."""
        rng, (fraction, one, whole) = self.rng, WIDE[kind]
        sign, top = rng.getrandbits(1) << (whole - 1), 2 * one + 1
        roll = rng.random()
        if roll < .35:  # a power of two: any, near 1, or at the ends of the normal ones
            exponent = rng.choice([rng.randint(1, top - 1), rng.randint(one - 6, one + 6), rng.choice([1, 2, 3, top - 3, top - 2, top - 1])])
            return sign | exponent << fraction
        if roll < .42:  # nearly one
            return sign | rng.randint(1, top - 1) << fraction | rng.choice([1, (1 << fraction) - 1])
        if roll < .5:  # below the normal ones, a power of two or not
            return sign | rng.choice([1 << rng.randrange(fraction), rng.randrange(1, 1 << fraction)])
        if roll < .58:
            return sign
        if roll < .64:
            return sign | top << fraction
        if roll < .68 and nan:
            return sign | top << fraction | 1 << (fraction - 1) | rng.getrandbits(fraction - 1)
        value = rng.choice([1.0, 1.0, -1.0, 2.0, 3.0, 0.5, 0.1, 6.0, 10.0, 1e10, 1 / 3, rng.uniform(-100, 100)])
        return struct.unpack("<Q", struct.pack("<d", value))[0] if kind == "double" else struct.unpack("<I", struct.pack("<f", value))[0]

    def usual(self, kind, bits):
        """Whether a constant is a finite number other than zero: with it an operation makes no NaN of a number."""
        fraction, one, whole = WIDE[kind]
        magnitude = bits & ((1 << (whole - 1)) - 1)
        return magnitude != 0 and magnitude >> fraction != 2 * one + 1

    def pin(self, kind, v):
        """The value, or one fixed NaN for any."""
        fraction, one, _ = WIDE[kind]
        nan = spelled(kind, (2 * one + 1) << fraction | 1 << (fraction - 1))
        return self.make(f"select i1 {self.make(f'fcmp uno {kind} {v}, {v}')}, {kind} {nan}, {kind} {v}")

    def fp(self, kind, depth=2):
        rng = self.rng
        roll = rng.random()
        if depth <= 0 or roll < .15:
            return self.variable(kind) if rng.random() < .85 else spelled(kind, self.number(kind, True))
        if roll < .4:
            op = rng.choice(["fadd", "fsub", "fmul", "fmul", "fdiv"])
            return self.pin(kind, self.make(f"{op} {kind} {self.fp(kind, depth - 1)}, {self.fp(kind, depth - 1)}"))
        if roll < .66:  # against a constant, which stands on either side
            op, bits, x = rng.choice(["fdiv", "fdiv", "fdiv", "fmul", "fmul", "fadd", "fsub"]), self.number(kind), self.fp(kind, depth - 1)
            pair = f"{spelled(kind, bits)}, {x}" if rng.random() < .2 else f"{x}, {spelled(kind, bits)}"
            v = self.make(f"{op} {kind} {pair}")
            return v if self.usual(kind, bits) else self.pin(kind, v)
        if roll < .74:
            n = rng.choice(code.INTS)
            return self.make(f"{rng.choice(['sitofp', 'sitofp', 'uitofp'])} i{n} {self.integer(n, depth - 1)} to {kind}")
        if roll < .8:
            other = "float" if kind == "double" else "double"
            return self.make(f"{'fpext' if kind == 'double' else 'fptrunc'} {other} {self.fp(other, depth - 1)} to {kind}")
        if roll < .86:
            return self.pin(kind, self.make(f"intrinsic llvm.sqrt.f{WIDE[kind][2]}({kind} {self.fp(kind, depth - 1)})"))
        if roll < .9:
            return self.make(f"intrinsic llvm.fabs.f{WIDE[kind][2]}({kind} {self.fp(kind, depth - 1)})")
        if roll < .915:
            return self.make(f"load {kind}, ptr {self.place(kind)}, align {WIDE[kind][2] // 8}")
        if roll < .935 and kind == "double":
            return self.pin(kind, self.make(f'call double (double) asm "{ROUND}", "=x,x"(double {self.fp(kind, depth - 1)})'))
        if roll < .94:
            return self.make(f"intrinsic llvm.copysign.f{WIDE[kind][2]}({kind} {self.fp(kind, depth - 1)}, {kind} {self.fp(kind, depth - 1)})")
        if roll < .955:
            # llc makes -(-1.0 / x) into 1.0 / x: right for every number, and the other sign for a NaN.
            return self.make(f"fneg {kind} {self.pin(kind, self.fp(kind, depth - 1))}")
        return self.make(f"select i1 {self.truth()}, {kind} {self.fp(kind, depth - 1)}, {kind} {self.fp(kind, depth - 1)}")

    def double(self, depth=1):  # what the integers of the plain functions are made of
        return self.bounded(self.fp("double", depth))

    def test(self, depth=1):
        rng, kind = self.rng, self.rng.choice(["double", "double", "float"])
        if rng.random() < .15:
            return self.make(f"icmp {rng.choice(['slt', 'eq', 'ugt'])} i32 {self.integer(32, 1)}, {rng.randint(-3, 20)}")
        x = self.fp(kind, depth)
        y = x if rng.random() < .1 else self.fp(kind, depth - 1) if rng.random() < .5 else spelled(kind, self.number(kind, True))
        return self.make(f"fcmp {rng.choice(ORDERS)} {kind} {x}, {y}")

    def truth(self):
        """A test, or two or three of one value or of several together."""
        rng = self.rng
        roll = rng.random()
        if roll < .1:
            return self.make(f"load i1, ptr {rng.choice(self.flags)}, align 1")
        if roll < .5:
            return self.test()
        if roll < .75:  # whether a value lies within two bounds, or outside of them, as a checked conversion asks
            kind = rng.choice(["double", "double", "float"])
            x = self.fp(kind, 1)
            first = self.make(f"fcmp {rng.choice(['ole', 'olt', 'ugt', 'uge', 'ule'])} {kind} {x}, {spelled(kind, self.number(kind))}")
            second = self.make(f"fcmp {rng.choice(['oge', 'ogt', 'ult', 'ule', 'uge'])} {kind} {x}, {spelled(kind, self.number(kind))}")
        else:
            first, second = self.test(), self.test()
        both = self.make(f"{rng.choice(['or', 'or', 'and', 'and', 'xor'])} i1 {first}, {second}")
        if rng.random() < .15:
            both = self.make(f"{rng.choice(['or', 'and'])} i1 {self.test()}, {both}")
        if rng.random() < .15:
            self.emit(f"store i1 {rng.choice([first, both])}, ptr {rng.choice(self.flags)}, align 1")
        return self.make(f"xor i1 {both}, true") if rng.random() < .1 else both

    def place(self, kind, at=None):
        """The address of a number in the block: at a constant distance, or by an index."""
        rng, size = self.rng, WIDE[kind][2] // 8
        if at is None and rng.random() < .15:  # a field of a global
            field = rng.choice([("i32 0",), ("i32 2", f"i64 {rng.randrange(5)}")] if kind == "double" else [("i32 1",), ("i32 3", f"i64 {rng.randrange(6)}")])
            return self.make(f"getelementptr inbounds %F, ptr @shared, i32 0, {', '.join(field)}")
        if at is None and rng.random() < .4:
            return self.make(f"getelementptr inbounds {kind}, ptr %m, i64 {rng.randrange(code.BLOCK // size)}")
        index = self.make(f"and i64 {at or self.integer(64, 0)}, {code.BLOCK // size - 1}")
        return self.make(f"getelementptr inbounds {kind}, ptr %m, i64 {index}")

    def assign(self, kind=None):
        kind = kind or self.rng.choice(["double"] * 5 + ["float"] * 3 + ["i32", "i64"])
        if kind[0] == "i":
            return super().assign(kind)
        self.emit(f"store {kind} {self.fp(kind, self.rng.choice([1, 2, 3]))}, ptr {self.slot(kind)}, align {WIDE[kind][2] // 8}")

    def walk(self):
        """A loop whose sum goes from turn to turn, over the numbers of the block, or that writes one for every number."""
        rng, kind = self.rng, self.rng.choice(["double", "double", "float"])
        counter, total = self.own_slot("i64"), self.slot(kind)
        self.emit(f"store i64 0, ptr {counter}, align 8")
        head, body, out = self.label(), self.label(), self.label()
        self.jump(head)
        self.start(head)
        i = self.make(f"load i64, ptr {counter}, align 8")
        self.emit(f"br i1 {self.make(f'icmp slt i64 {i}, {rng.randint(1, 24)}')}, label %{body}, label %{out}")
        self.start(body)
        size = WIDE[kind][2] // 8
        x = self.make(f"load {kind}, ptr {self.place(kind, i)}, align {size}")
        n = rng.choice([32, 64])
        counted = self.make(f"sitofp i{n} {i if n == 64 else self.make(f'trunc i64 {i} to i32')} to {kind}")
        for _ in range(rng.randint(1, 4)):
            other = rng.choice([counted, self.variable(kind), spelled(kind, self.number(kind)), self.make(f"load {kind}, ptr {total}, align {size}")])
            x = self.pin(kind, self.make(f"{rng.choice(['fadd', 'fsub', 'fmul', 'fdiv'])} {kind} {', '.join(rng.sample([x, other], 2))}"))
        if rng.random() < .7:
            old = self.make(f"load {kind}, ptr {total}, align {size}")
            self.emit(f"store {kind} {self.pin(kind, self.make(f'fadd {kind} {old}, {x}'))}, ptr {total}, align {size}")
        else:
            self.emit(f"store {kind} {x}, ptr {self.place(kind, i)}, align {size}")
        if rng.random() < .3:
            leave, on = self.label(), self.label()
            self.emit(f"br i1 {self.make(f'fcmp {rng.choice(ORDERS)} {kind} {x}, {spelled(kind, self.number(kind))}')}, label %{leave}, label %{on}")
            self.start(leave)
            self.assign(kind)
            self.jump(out)
            self.start(on)
        if rng.random() < .2:
            self.called()
        if rng.random() < .3:
            self.carried()
        self.emit(f"store i64 {self.make(f'add i64 {i}, 1')}, ptr {counter}, align 8")
        self.jump(head)
        self.start(out)

    def carried(self):
        """A float kept as the word a union has for it, and read again: by itself, or as the integer it is not."""
        rng = self.rng
        name, kind = rng.choice(self.words)
        word = f"i{WIDE[kind][2]}"
        size = WIDE[kind][2] // 8
        if rng.random() < .55:
            v = self.make(f"bitcast {kind} {self.fp(kind, 1)} to {word}") if rng.random() < .85 else rng.choice(["0", "0", self.variable(word)])
            self.emit(f"store {word} {v}, ptr {name}, align {size}")
        else:
            v = self.make(f"load {word}, ptr {name}, align {size}")
            if rng.random() < .1:
                self.emit(f"store {word} {v}, ptr {self.slot(word)}, align {size}")
            self.emit(f"store {kind} {self.make(f'bitcast {word} {v} to {kind}')}, ptr {self.slot(kind)}, align {size}")

    def called(self):
        made = self.make(f"call double (double, i64) @mixd(double {self.bounded(self.variable('double'))}, i64 {self.variable('i64')})")
        self.emit(f"store double {made}, ptr {self.slot('double')}, align 8")

    def statement(self, depth):
        self.budget -= 1
        rng = self.rng
        roll = rng.random()
        if roll < .4 or self.budget <= 0:
            self.assign()
        elif roll < .55:
            kind = rng.choice(["double", "float"])
            self.emit(f"store {kind} {self.fp(kind, 2)}, ptr {self.place(kind)}, align {WIDE[kind][2] // 8}")
        elif roll < .6:
            self.called()
        elif roll < .62:
            made = self.make(f'call i64 (i64) asm "{WRITE_OVER}", {WRITTEN}(i64 {self.integer(64, 1)})')
            self.emit(f"store i64 {made}, ptr {self.slot('i64')}, align 8")
        elif roll < .7:
            self.carried()
        elif roll < .8:
            self.walk()
        else:
            yes, no, out = self.label(), self.label(), self.label()
            self.emit(f"br i1 {self.truth()}, label %{yes}, label %{no}")
            for way in (yes, no):
                self.start(way)
                for _ in range(rng.randint(0, 2)):
                    self.statement(depth + 1) if depth < 3 else self.assign()
                self.jump(out)
            self.start(out)

    def tiny(self):
        self.build()

    def build(self):
        self.allocas, self.flags, rng = [], ["%i1.0", "%i1.1"], self.rng
        many = rng.choice([1, 1, 3])
        for kind, count in (("double", rng.randint(2, 6) * many), ("float", rng.randint(1, 4) * many), ("i8", 1), ("i16", 1), ("i32", 2), ("i64", 2)):
            self.slots += [(f"%{kind}.{k}", kind) for k in range(count)]
        for name, kind in self.slots:
            if kind in WIDE:
                size = WIDE[kind][2] // 8
                v = rng.choice([lambda: spelled(kind, self.number(kind, True)), lambda: self.make(f"load {kind}, ptr {self.make(f'getelementptr inbounds {kind}, ptr %m, i64 {rng.randrange(code.BLOCK // size)}')}, align {size}"),
                                lambda: self.make(f"sitofp i{'64 %a' if kind == 'double' else '32 %d'} to {kind}"), lambda: "%g" if kind == "double" else self.make("fptrunc double %g to float")])()
            else:
                size = int(kind[1:]) // 8
                v = {8: "%a", 4: "%c"}.get(size) or self.make(f"trunc i64 %b to {kind}")
            self.emit(f"store {kind} {v}, ptr {name}, align {size}")
        for name in self.flags:
            self.emit(f"store i1 {self.make(f'icmp slt i32 %d, {rng.randint(-5, 20)}')}, ptr {name}, align 1")
        self.words = [(self.own_slot("i64"), "double"), (self.own_slot("i64"), "double"), (self.own_slot("i32"), "float")]
        for name, kind in self.words:
            self.emit(f"store i{WIDE[kind][2]} 0, ptr {name}, align {WIDE[kind][2] // 8}")
        while self.budget > 0:
            self.statement(0)
        total = self.variable("i64")
        for name, kind in self.slots:
            size = WIDE[kind][2] // 8 if kind in WIDE else int(kind[1:]) // 8
            v = self.make(f"load {kind}, ptr {name}, align {size}")
            if kind in WIDE:
                v = self.make(f"bitcast {kind} {v} to i{size * 8}")
            if size < 8:
                v = self.make(f"sext i{size * 8} {v} to i64")
            total = self.make(f"xor i64 {self.make(f'mul i64 {total}, 31')}, {v}")
        self.emit(f"ret i64 {total}")


def module(first, last):
    return HEADER + "\n" + "\n".join(FloatFunction(seed, []).text() for seed in range(first, last))
