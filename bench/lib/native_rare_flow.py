"""Random functions around what the allocator sets aside: a loop that reads more numbers on every turn than there are registers to
spare, and a way it seldom takes with numbers and a loop of its own, on which some of the others are read, changed on a part of it,
or left alone. The way is left from its end, from its middle too, or for a second way as rare. Kind `rare` of native_code_flow.py."""
import native_code_flow as code

ORDERS = ["eq", "ne", "ult", "ugt", "slt", "sgt"]


class RareFunction(code.Function):
    shuffle = True

    def read(self, name):
        kind = self.kinds[name]
        return self.make(f"load {kind}, ptr {name}, align {code.bits(kind) // 8}")

    def write(self, name, v):
        kind = self.kinds[name]
        self.emit(f"store {kind} {v}, ptr {name}, align {code.bits(kind) // 8}")

    def held(self, kind, v):
        name = self.own_slot(kind)
        self.kinds[name] = kind
        self.write(name, v)
        return name

    def number(self, name):
        """What the slot holds, as 64 bits."""
        v, kind = self.read(name), self.kinds[name]
        if kind == "double":
            return self.make(f"bitcast double {v} to i64")
        return v if kind == "i64" else self.make(f"{self.rng.choice(['sext', 'zext'])} {kind} {v} to i64")

    def fold(self, sum_, names):
        rng = self.rng
        v = self.read(sum_)
        for name in names:
            v = self.make(f"{rng.choice(['add', 'xor', 'sub', 'add'])} i64 {v}, {self.number(name)}")
            if rng.random() < .3:
                v = self.make(f"mul i64 {v}, {rng.choice([3, 5, 7, 31, 1099511628211])}")
        self.write(sum_, v)

    def change(self, name):
        rng, kind = self.rng, self.kinds[name]
        if kind == "double":
            self.write(name, self.make(f"fadd double {self.read(name)}, {rng.choice(['1.0', '0.5', '-2.0'])}"))
        else:
            self.write(name, self.make(f"{rng.choice(['add', 'xor', 'mul'])} {kind} {self.read(name)}, {rng.choice([1, 3, -7, 255])}"))

    def turn(self, count, inside):
        """`count` turns of what `inside` writes."""
        i, head, body, end = self.held("i32", 0), self.label(), self.label(), self.label()
        self.jump(head)
        self.start(head)
        self.emit(f"br i1 {self.make(f'icmp slt i32 {self.read(i)}, {count}')}, label %{body}, label %{end}")
        self.start(body)
        inside(i)
        self.write(i, self.make(f"add nsw i32 {self.read(i)}, 1"))
        self.jump(head)
        self.start(end)

    def seldom(self, cond, yes, no):
        if self.rng.random() < .85:
            cond = self.make(f"intrinsic llvm.expect.i1(i1 {cond}, i1 false)")
        self.emit(f"br i1 {cond}, label %{yes}, label %{no}")

    def way(self, hot, sum_, next_, deep):
        """The rare way: the block that begins it is open."""
        rng = self.rng
        own = [self.held("i64", self.make(f"load i64, ptr {self.make(f'getelementptr inbounds i64, ptr %m, i64 {rng.randrange(40)}')}, align 8")) for _ in range(rng.randint(1, 11))]

        def around(_):
            for k, name in enumerate(own):
                self.write(name, self.make(f"{rng.choice(['add', 'xor'])} i64 {self.read(name)}, {self.read(own[(k + 1) % len(own)])}"))

        if rng.random() < .8:
            self.turn(rng.choice([1, 2, 3, 9]), around)
        some = [name for name in hot if rng.random() < rng.choice([0, 0, 0, .15, .4])]
        if some and rng.random() < .5:
            self.fold(sum_, some)
        if some and rng.random() < .6:  # changed on a part of the way
            part, on = self.label(), self.label()
            self.emit(f"br i1 {self.make(f'icmp {rng.choice(ORDERS)} i64 {self.read(own[0])}, {rng.choice([0, 7, 1000])}')}, label %{part}, label %{on}")
            self.start(part)
            for name in some[:3]:
                self.change(name)
            self.jump(on)
            self.start(on)
        if rng.random() < .5:
            self.write(own[0], self.make(f"call i64 (i64, i64) @mix(i64 {self.read(own[-1])}, i64 {self.read(own[0])})"))
        if rng.random() < .35:  # left from the middle
            on = self.label()
            self.emit(f"br i1 {self.make(f'icmp {rng.choice(ORDERS)} i64 {self.read(own[-1])}, {rng.choice([0, 7, -1000])}')}, label %{next_}, label %{on}")
            self.start(on)
        if deep and rng.random() < .3:
            again, on = self.label(), self.label()
            self.seldom(self.make(f"icmp eq i64 {self.make(f'and i64 {self.read(own[0])}, 3')}, 0"), again, on)
            self.start(again)
            self.way(hot, sum_, on if rng.random() < .7 else next_, False)
            self.start(on)
        self.fold(sum_, own if rng.random() < .8 else own[:1])
        self.jump(next_)

    def rare(self):
        rng = self.rng
        hot = []
        for _ in range(rng.randint(3, 15)):
            kind = rng.choice(["i64", "i64", "i64", "i32", "i32", "i8", "double"])
            if kind == "double":
                hot.append(self.held(kind, self.bounded(self.double(1))))
            else:
                hot.append(self.held(kind, self.integer(int(kind[1:]), 1)))
        sum_ = self.held("i64", 0)

        def inside(i):
            at = self.read(i)
            self.fold(sum_, hot)
            for name in hot:
                if rng.random() < .15:
                    self.change(name)
            if rng.random() < .15:
                self.write(sum_, self.make(f"call i64 (i64, i64) @mix(i64 {self.read(sum_)}, i64 {self.number(hot[0])})"))
            for _ in range(rng.choice([1, 1, 2])):
                begin, next_ = self.label(), self.label()
                asked = self.make(f"icmp eq i32 {at}, {rng.randrange(6)}") if rng.random() < .5 else self.make(f"icmp eq i64 {self.make(f'and i64 {self.read(sum_)}, {rng.choice([1, 3, 7])}')}, 0")
                self.seldom(asked, begin, next_)
                self.start(begin)
                self.way(hot, sum_, next_, True)
                self.start(next_)

        self.turn(rng.randint(2, 12), inside)
        for name in [sum_, *(name for name in hot if rng.random() < .5)]:
            slot = self.slot("i64")
            old = self.make(f"load i64, ptr {slot}, align 8")
            self.emit(f"store i64 {self.make(f'''xor i64 {self.make(f'mul i64 {old}, 5')}, {self.number(name)}''')}, ptr {slot}, align 8")

    def build(self):
        self.kinds = {}
        self.budget = 6
        super().build()

    def statement(self, depth):
        if depth > 0 or self.rng.random() < .35:
            super().statement(depth)
            return
        self.budget -= 3
        self.rare()


def module(first, last):
    leaves, parts = [], []
    for seed in range(first, last):
        made = RareFunction(seed, leaves[-6:])
        if not made.calls:
            leaves.append(seed)
        parts.append(made.text())
    return code.HEADER + "\n" + "\n".join(parts)


OUTSIDE = code.OUTSIDE
for_target, sources = code.for_target, code.sources
