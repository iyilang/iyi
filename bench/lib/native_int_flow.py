"""Random functions around what the integer rules look for: sums, products and masks whose low half alone is read, products by
constants beside a power of two or a small odd number times one, divisions whose sides are known to be small, two compares of
one value with constants, two ways that end in the same store, and runs of memory filled a word at a time. Kind `int` of
native_code_flow.py."""
import native_code_flow as code

INTS = [8, 16, 32, 64]
LOW = 4294967295
ORDERS = ["eq", "ne", "ult", "ule", "ugt", "uge", "slt", "sle", "sgt", "sge"]


class IntFunction(code.Function):
    shuffle = True

    def edge(self, n):
        """A constant near an end of some width."""
        rng = self.rng
        v = rng.choice([0, 1 << n - 1, 127, 255, 32767, 65535, 2147483647, LOW, -128, -32768, -2147483648, 48, 57, rng.getrandbits(n), rng.randint(-20, 20)]) + rng.choice([0, 0, 0, 1, -1])
        v &= (1 << n) - 1
        return v - (1 << n) if v >> n - 1 else v

    def wild(self, n):
        """A value of n bits, often one of the ends a carry or a borrow starts from."""
        rng = self.rng
        v = self.integer(n, 1)
        roll = rng.random()
        if roll < .15:
            return str(self.edge(n))
        if roll < .35:
            return self.make(f"select i1 {self.truth()}, i{n} {v}, i{n} {rng.choice([0, -1, self.edge(n)])}")
        return v if v[0] == "%" else self.make(f"xor i{n} {self.variable(f'i{n}')}, {v}")

    def keep(self, n, v):
        w = self.rng.choice([32, 64])
        if n < w:
            v = self.make(f"{self.rng.choice(['sext', 'zext'])} i{n} {v} to i{w}")
        elif n > w:
            v = self.make(f"trunc i{n} {v} to i{w}")
        slot = self.slot(f"i{w}")
        old = self.make(f"load i{w}, ptr {slot}, align {w // 8}")
        self.emit(f"""store i{w} {self.make(f"xor i{w} {self.make(f'mul i{w} {old}, 5')}, {v}")}, ptr {slot}, align {w // 8}""")

    def factor(self, n):
        rng = self.rng
        k = rng.randrange(n)
        v = rng.choice([(1 << k) + 1, (1 << k) - 1, 3 << k, 5 << k, 9 << k, 1 << k, 0, 33, 31, 10, 7, 100, -1, -(1 << k), rng.getrandbits(n), rng.randint(-40, 40)]) & (1 << n) - 1
        return v - (1 << n) if v >> n - 1 else v

    def one_step(self, n, v):
        rng = self.rng
        op = rng.choice(["add", "sub", "mul", "mul", "mul", "and", "or", "xor", "shl"])
        if op == "shl":
            return self.make(f"shl i{n} {v}, {rng.choice([1, 5, n // 2 - 1, n // 2, n - 1, rng.randrange(n)])}")
        other = str(self.factor(n)) if op == "mul" and rng.random() < .8 else str(self.edge(n)) if rng.random() < .5 else self.wild(n)
        pair = [v, other]
        if rng.random() < .25:
            pair.reverse()
        return self.make(f"{op} i{n} {pair[0]}, {pair[1]}")

    def low_halves(self):
        """Steps of 64 or 32 bits, and what clears the high half behind some of them."""
        rng = self.rng
        n = rng.choice([64, 64, 32])
        v = self.wild(n)
        if v[0] != "%":
            v = self.make(f"or i{n} {self.variable(f'i{n}')}, {v}")
        for _ in range(rng.randint(1, 4)):
            v = self.one_step(n, v)
            again = v
            if n == 64 and rng.random() < .75:
                v = self.make(f"and i64 {v}, {LOW if rng.random() < .85 else rng.choice([LOW >> 1, LOW * 2 + 1, 65535, -LOW - 1])}")
            elif n == 32 and rng.random() < .5:
                wide = self.make(f"zext i32 {v} to i64")
                self.keep(64, self.one_step(64, wide))
            if rng.random() < .2:  # the high half is read too
                self.keep(n, again)
        if rng.random() < .3:
            self.keep(8, self.make(f"zext i1 {self.make(f'icmp {rng.choice(ORDERS)} i{n} {v}, {self.edge(n)}')} to i8"))
        self.keep(n, v)

    def checksum(self):
        """`h = (h * a + b) & low`, a turn a byte."""
        rng = self.rng
        n = rng.choice([64, 64, 32])
        h, i, head, inner, end = self.own_slot(f"i{n}"), self.own_slot("i32"), self.label(), self.label(), self.label()
        self.emit(f"store i{n} {self.wild(n)}, ptr {h}, align {n // 8}")
        self.emit(f"store i32 0, ptr {i}, align 4")
        self.jump(head)
        self.start(head)
        at = self.make(f"load i32, ptr {i}, align 4")
        self.emit(f"br i1 {self.make(f'icmp slt i32 {at}, {rng.randint(0, 12)}')}, label %{inner}, label %{end}")
        self.start(inner)
        letter = self.make(f"load i8, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i32 {at}')}, align 1")
        letter = self.make(f"{rng.choice(['zext', 'sext'])} i8 {letter} to i{n}")
        v = self.make(f"mul i{n} {self.make(f'load i{n}, ptr {h}, align {n // 8}')}, {self.factor(n)}")
        v = self.make(f"{rng.choice(['add', 'xor', 'sub'])} i{n} {v}, {letter}")
        if n == 64 and rng.random() < .8:
            v = self.make(f"and i64 {v}, {LOW}")
        self.emit(f"store i{n} {v}, ptr {h}, align {n // 8}")
        self.emit(f"store i32 {self.make(f'add nsw i32 {at}, 1')}, ptr {i}, align 4")
        self.jump(head)
        self.start(end)
        self.keep(n, self.make(f"load i{n}, ptr {h}, align {n // 8}"))

    def small_divisions(self):
        """A division by no constant, of numbers a mask, a shift or a cast keeps small, or none does."""
        rng = self.rng
        n = rng.choice([8, 16, 32, 32, 64, 64])

        def narrow(v):
            roll = rng.random()
            if n < 64 or roll >= .7:
                return v
            if roll < .3:
                return self.make(f"and i64 {v}, {rng.choice([LOW, LOW >> 1, 1000, LOW * 2 + 1])}")
            if roll < .5:
                return self.make(f"lshr i64 {v}, {rng.choice([31, 32, 33, 40])}")
            return self.make(f"{rng.choice(['zext', 'zext', 'sext'])} i32 {self.wild(32)} to i64")

        a, b = narrow(self.wild(n)), narrow(self.wild(n))
        op = rng.choice(["udiv", "urem", "udiv", "urem", "sdiv", "srem"])
        if n == 64 and rng.random() < .5:  # not zero, and its greatest known still: at 2^32 and on both sides of it
            b = self.make(f"add i64 {self.make(f'and i64 {b}, {rng.choice([LOW, LOW >> 1, LOW - 1, 1000, LOW * 2 + 1])}')}, 1")
        else:
            b = self.make(f"or i{n} {b}, {rng.choice([1, 1, 2, 16])}")
        if op[0] == "s":  # never the least number by -1
            if rng.random() < .5:
                a = self.make(f"{rng.choice(['lshr', 'ashr'])} i{n} {a}, 1")
            else:
                b = self.make(f"or i{n} {self.make(f'and i{n} {b}, 127')}, 1") if n > 8 else self.make(f"or i8 {self.make(f'and i8 {b}, 63')}, 1")
        self.keep(n, self.make(f"{op} i{n} {a}, {b}"))
        if rng.random() < .3:
            self.keep(n, self.make(f"{op[0]}{'rem' if op[1:] == 'div' else 'div'} i{n} {a}, {b}"))

    def two_compares(self):
        rng = self.rng
        n = rng.choice(INTS)
        x = self.wild(n)
        if x[0] != "%":
            x = self.make(f"sub i{n} {self.variable(f'i{n}')}, {x}")
        tests = []
        near = self.edge(n)
        for k in range(rng.choice([2, 2, 3])):
            c = self.edge(n) if k == 0 or rng.random() < .5 else near + rng.choice([0, 1, -1])
            c &= (1 << n) - 1
            c = near = c - (1 << n) if c >> n - 1 else c
            tests.append(self.make(f"icmp {rng.choice(ORDERS)} i{n} {x}, {c}"))
        rng.shuffle(tests)
        v = tests[0]
        for t in tests[1:]:
            v = self.make(f"{rng.choice(['and', 'or'])} i1 {v}, {t}")
        if rng.random() < .25:
            self.keep(8, self.make(f"zext i1 {tests[-1]} to i8"))
        if rng.random() < .5:
            yes, end = self.label(), self.label()
            self.emit(f"br i1 {v}, label %{yes}, label %{end}")
            self.start(yes)
            if rng.random() < .3:
                self.emit(f"ret i64 {self.edge(64)}")
            else:
                self.assign()
                self.jump(end)
            self.start(end)
        else:
            self.keep(8, self.make(f"zext i1 {v} to i8"))

    def borrow(self):
        """A difference of limbs, or a choice like it: two ways that end in a store to one place and hand on a number each."""
        rng = self.rng
        n = rng.choice([64, 64, 32, 8])
        size, b, i = n // 8, self.own_slot(f"i{n}"), self.own_slot("i32")
        head, inner, yes, no, end, step = [self.label() for _ in range(6)]
        self.emit(f"store i{n} {rng.choice(['0', '1', self.wild(n)])}, ptr {b}, align {size}")
        self.emit(f"store i32 0, ptr {i}, align 4")
        self.jump(head)
        self.start(head)
        at = self.make(f"load i32, ptr {i}, align 4")
        self.emit(f"br i1 {self.make(f'icmp slt i32 {at}, {rng.randint(0, 9)}')}, label %{inner}, label %{end}")
        self.start(inner)
        place = lambda far: self.make(f"getelementptr inbounds i{n}, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {far}')}, i32 {at}")
        x = self.make(f"load i{n}, ptr {place(rng.choice([0, 8, 80]))}, align 1")
        y = self.make(f"load i{n}, ptr {place(rng.choice([0, 80, 160]))}, align 1")
        old = self.make(f"load i{n}, ptr {b}, align {size}")
        if n == 64 and rng.random() < .6:
            x, y = self.make(f"and i64 {x}, {LOW}"), self.make(f"and i64 {y}, {LOW}")
        y = self.make(f"add i{n} {y}, {old}")
        to = place(rng.choice([160, 240, 0]))
        self.emit(f"br i1 {self.make(f'icmp {rng.choice(ORDERS)} i{n} {x}, {y}')}, label %{yes}, label %{no}")
        for name, more, last in ((yes, rng.choice([None, None, 1 << n // 2]), rng.choice([0, 1])), (no, rng.choice([1 << n // 2, 1 << n // 2, None]), rng.choice([1, 1, 0, 7]))):
            self.start(name)
            v = self.make(f"add i{n} {x}, {more}") if more else x
            v = self.make(f"{rng.choice(['sub', 'sub', 'sub', 'xor'])} i{n} {v}, {y}")
            other = place(320) if rng.random() < .1 else to
            self.emit(f"store {'volatile ' if rng.random() < .05 else ''}i{n} {v}, ptr {other}, align {rng.choice([1, 1, 1, size]) if other == to else 1}")
            self.emit(f"store i{n} {last if rng.random() < .85 else v}, ptr {b}, align {size}")
            if rng.random() < .05:
                self.emit(f"call void (ptr, i64) @poke(ptr %m, i64 {self.integer(64, 0)})")
            self.jump(step)
        self.start(step)
        self.emit(f"store i32 {self.make(f'add nsw i32 {at}, 1')}, ptr {i}, align 4")
        self.jump(head)
        self.start(end)
        self.keep(n, self.make(f"load i{n}, ptr {b}, align {size}"))

    def filled(self):
        """Memory filled a word at a time by a count of bytes, up to a number of them that need not be a multiple."""
        rng = self.rng
        size = rng.choice([8, 8, 8, 4, 16])
        n, step = size * 8 if size < 16 else 64, size
        i, p = self.own_slot("i64"), self.own_slot("ptr")
        head, inner, end = self.label(), self.label(), self.label()
        base = self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.choice([0, 8, 24, 3])}")
        count = str(rng.randrange(0, 260)) if rng.random() < .5 else self.make(f"and i64 {self.integer(64, 1)}, 255")
        value = rng.choice(["0", "0", "-1", "72340172838076673" if n == 64 else "16843009", self.wild(n)])
        self.emit(f"store i64 0, ptr {i}, align 8")
        self.emit(f"store ptr {base}, ptr {p}, align 8")
        self.jump(head)
        self.start(head)
        at = self.make(f"load i64, ptr {i}, align 8")
        after = self.make(f"add i64 {at}, {step}")
        self.emit(f"br i1 {self.make(f'icmp {rng.choice(["ule", "ule", "ult", "sle"])} i64 {after}, {count}')}, label %{inner}, label %{end}")
        self.start(inner)
        here = self.make(f"load ptr, ptr {p}, align 8")
        to = here if rng.random() < .6 else self.make(f"getelementptr inbounds i8, ptr {base}, i64 {at}")
        self.emit(f"store i{n} {value}, ptr {to}, align {rng.choice([1, n // 8])}")
        if size == 16:
            self.emit(f"store i64 {value}, ptr {self.make(f'getelementptr inbounds i8, ptr {to}, i64 8')}, align 1")
        self.emit(f"store ptr {self.make(f'getelementptr inbounds i8, ptr {here}, i64 {step}')}, ptr {p}, align 8")
        self.emit(f"store i64 {after}, ptr {i}, align 8")
        self.jump(head)
        self.start(end)
        self.keep(64, self.make(f"load i64, ptr {i}, align 8"))
        if rng.random() < .5:
            self.keep(8, self.make(f"load i8, ptr {self.make(f'load ptr, ptr {p}, align 8')}, align 1"))

    def build(self):
        self.budget += 8
        super().build()

    def statement(self, depth):
        if depth > 2 or self.rng.random() < .2:
            super().statement(depth)
            return
        self.budget -= 2
        self.rng.choice([self.low_halves, self.low_halves, self.checksum, self.small_divisions, self.small_divisions, self.two_compares, self.two_compares, self.borrow, self.filled])()


def module(first, last):
    leaves, parts = [], []
    for seed in range(first, last):
        made = IntFunction(seed, leaves[-6:])
        if not made.calls:
            leaves.append(seed)
        parts.append(made.text())
    return code.HEADER + "\n" + "\n".join(parts)


OUTSIDE = code.OUTSIDE
for_target, sources = code.for_target, code.sources
