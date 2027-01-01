#!/usr/bin/env python3
"""native_rule_flow.py: the functions that native_code_flow.py --kind rule checks.

Each statement is the code one group of the optimizer's or the back end's rules looks for, with everything around it varied that the
rule has to ask about: the width (i1 to i128, double, pointer), the constants, whether a value is read again behind the place, whether
a block has another way in, whether a flag of the operation is asked. The other kinds are random programs, in which such code is
rare or never of an odd width.

Every function has functions of its own that only it calls (fixed-params, inline), with one constant at every call or with two.
"""
import native_code_flow as code

HEADER = code.HEADER + """%P = type { i32, [2 x i64] }
%Q = type { i64, i32, i16, i8 }
%R = type { %Q, double }
%"Array(Int32)" = type { i32, i32, ptr }
@one = internal global i64 41, align 8
@two = internal global i64 1042, align 8
@list = external global i8
"""
# The runtime's allocating entry, as the entry pass follows it. A module has it whole, or without its header's store, or with what makes
# that pass keep the call at ONCE or TWICE, or the call on two ways.
ENTRY = """@asked = internal global i64 0, align 8
@area = internal global %P { i32 3, [2 x i64] [ i64 5, i64 9 ] }, align 8
declare external void @refill(ptr, i64)
declare external void @fail(i64)
declare external i1 @narrow1(i1, i64)
declare external i8 @narrow8(i8, i64)
declare external i16 @narrow16(i16, i64)
declare external i32 @narrow32(i32, i64)
declare external ptr @take(i64, i1, i64, i64)
declare external void @kept(ptr, i64, ptr)
define external ptr @__iyi_new(i64 %size, i64 %type, i64 %flags) {
entry:
  %h = and i64 %flags, 1
  %wanted = icmp ne i64 %h, 0
  %large = icmp ugt i64 %size, 64
  br i1 %large, label %big, label %small
big:
  br label %known
small:
  br label %known
known:
  %headed = phi i1 [ true, label %big ], [ %wanted, label %small ]
  %clear = xor i1 %wanted, true
  %w = zext i1 %headed to i64
  %bits = shl i64 %w, 5
  %more = add i64 %type, 1
ONCETAKEN  %hint = intrinsic llvm.expect.i1(i1 %headed, i1 false)
  br i1 %hint, label %header, label %plain
header:
  %before = getelementptr inbounds i8, ptr %at, i64 -8
HEADED  br label %done
plain:
TWICE  br label %done
done:
  ret ptr %at
}
"""
TAKEN = "  %at = call ptr (i64, i1, i64, i64) @take(i64 %size, i1 %clear, i64 %bits, i64 %type)\n"
# One call on each of two ways, which the size alone decides.
TAKEN_APART = """  br i1 %large, label %far, label %near
far:
  %more_bits = or i64 %bits, 64
  %one = call ptr (i64, i1, i64, i64) @take(i64 %size, i1 %clear, i64 %more_bits, i64 %type)
  br label %taken
near:
  %two = call ptr (i64, i1, i64, i64) @take(i64 %size, i1 %clear, i64 %bits, i64 %type)
  br label %taken
taken:
  %at = phi ptr [ %one, label %far ], [ %two, label %near ]
"""
HEADED = "  store i64 %more, ptr %before, align 8\n"
# The library's own way: the heap answers with a number, and the type goes over the upper half of the word before it.
HALF = """  %pair = intrinsic llvm.usub.with.overflow.i64(i64 %number, i64 8)
  %under = extractvalue { i64, i1 } %pair, 1
  %never = intrinsic llvm.expect.i1(i1 %under, i1 false)
  br i1 %never, label %low, label %fine
low:
  call void (i64) @fail(i64 77)
  unreachable
fine:
  %less = extractvalue { i64, i1 } %pair, 0
  %word = inttoptr i64 %less to ptr
  %was = load i64, ptr %word, align 8
  %kept = and i64 %was, 4294967295
  %upper = shl i64 %type, 32
  %whole = or i64 %kept, %upper
  store i64 %whole, ptr %word, align 8
"""
# The library's memcpy: the back end takes a function of that name for one.
COPY = """define internal void @memcpy(ptr %to, ptr %from, i64 %n) {
entry:
  %whole = and i64 %n, -SIZE
  br label %head
head:
  %i = phi i64 [ 0, label %entry ], [ %i1, label %turn ]
  %more = icmp ult i64 %i, %whole
  br i1 %more, label %turn, label %rest
turn:
  %s = getelementptr inbounds i8, ptr %from, i64 %i
  %d = getelementptr inbounds i8, ptr %to, i64 %i
WORDS  %i1 = add i64 %i, SIZE
  br label %head
rest:
  %j = phi i64 [ %whole, label %head ], [ %j1, label %byte ]
  %left = icmp ult i64 %j, %n
  br i1 %left, label %byte, label %end
byte:
  %sb = getelementptr inbounds i8, ptr %from, i64 %j
  %b = load i8, ptr %sb, align 1
  %db = getelementptr inbounds i8, ptr %to, i64 %j
  store i8 %b, ptr %db, align 1
  %j1 = add i64 %j, 1
  br label %rest
end:
  ret void
}
"""


def copy_text(number):
    """One module's memcpy, two or four words a turn: loaded and stored in their order, or either from the last to the first."""
    count = 4 if number % 3 else 2
    loads, stores = list(range(count)), list(range(count))
    if number % 4 & 1:
        loads.reverse()
    if number % 4 & 2:
        stores.reverse()
    lines = []
    for w in loads:
        lines += [f"  %sp{w} = getelementptr inbounds i8, ptr %s, i64 {8 * w}", f"  %w{w} = load i64, ptr %sp{w}, align 1"]
    for w in stores:
        lines += [f"  %dp{w} = getelementptr inbounds i8, ptr %d, i64 {8 * w}", f"  store i64 %w{w}, ptr %dp{w}, align 1"]
    return COPY.replace("WORDS", "\n".join(lines) + "\n").replace("SIZE", str(8 * count))


ONCE = "  %n = load i64, ptr @asked, align 8\n  %n1 = add i64 %n, %size\n  store i64 %n1, ptr @asked, align 8\n"
TWICE = "  %over = getelementptr inbounds i8, ptr %at, i64 -16\n  call void (ptr, i64, ptr) @kept(ptr %over, i64 8, ptr %at)\n"
OUTSIDE = code.OUTSIDE + [("list", 1), ("refill", 0), ("take", 0), ("kept", 0), ("fail", 0)] + [(f"narrow{n}", 0) for n in (1, 8, 16, 32)]
KINDS = ["i8", "i16", "i32", "i64", "i128"]
INTS = [8, 16, 32, 64]
ORDERS = ["ult", "ule", "ugt", "uge", "slt", "sle", "sgt", "sge"]


class RuleFunction(code.Function):
    own, copier, shuffle, widened, nested = (), False, True, frozenset(), False

    def constant(self, kind):
        if kind != "i128":
            return super().constant(kind)
        rng = self.rng
        value = rng.choice([0, 1, -1, 1 << 64, (1 << 64) - 1, 1 << 63, -(1 << 63), 1 << 127, 81985529216486895 << 64 | 7, rng.getrandbits(126), -rng.getrandbits(80), rng.randint(0, 300)])
        value &= (1 << 128) - 1
        return str(value - (1 << 128) if value >> 127 else value)

    def value(self, kind, depth=1):
        """A value of any kind, i1 and i128 among them."""
        rng = self.rng
        if kind == "i1":
            return self.truth()
        if kind == "double":
            return self.double(depth)
        if kind != "i128":
            return self.integer(int(kind[1:]), depth)
        roll = rng.random()
        if roll < .25:
            return self.constant(kind)
        if roll < .5 or depth <= 0:
            return self.make(f"{rng.choice(['sext', 'zext'])} i64 {self.integer(64, 0)} to i128")
        if roll < .7:
            high = self.make(f"shl i128 {self.make(f'zext i64 {self.integer(64, 0)} to i128')}, 64")
            return self.make(f"or i128 {high}, {self.make(f'zext i64 {self.integer(64, 0)} to i128')}")
        if roll < .8:
            return self.make(f"{rng.choice(['shl', 'lshr', 'ashr'])} i128 {self.value(kind, depth - 1)}, {rng.randrange(128)}")
        return self.make(f"{rng.choice(['add', 'sub', 'mul', 'and', 'or', 'xor'])} i128 {self.value(kind, depth - 1)}, {self.value(kind, depth - 1)}")

    def small(self, kind):
        """A value that is near the constants of a test about as often as not."""
        rng = self.rng
        v = self.value(kind)
        if v[0] != "%" or rng.random() < .35:
            return v if v[0] == "%" else self.make(f"add {kind} {v}, 0")
        return self.make(f"sub {kind} {self.make(f'and {kind} {v}, {rng.choice([3, 7, 31, 127])}')}, {rng.choice([0, 1, 4])}")

    def keep(self, kind, v):
        """What a value is counts in the function's result."""
        rng = self.rng
        if kind == "double":
            v, kind = self.make(f"bitcast double {v} to i64"), "i64"
        if kind == "i128":
            low, high = self.make(f"trunc i128 {v} to i64"), self.make(f"trunc i128 {self.make(f'lshr i128 {v}, 64')} to i64")
            v, kind = self.make(f"xor i64 {self.make(f'mul i64 {high}, 1000003')}, {low}"), "i64"
        if kind == "i1":
            v, kind = self.make(f"zext i1 {v} to i32"), "i32"
        slot = self.slot(kind)
        n = code.bits(kind) // 8
        old = self.make(f"load {kind}, ptr {slot}, align {n}")
        self.emit(f"""store {kind} {self.make(f"{rng.choice(['add', 'xor'])} {kind} {self.make(f'mul {kind} {old}, 5')}, {v}")}, ptr {slot}, align {n}""")

    def branch(self, cond, yes, no):
        if self.rng.random() < .15 and cond[0] == "%":
            cond = self.make(f"intrinsic llvm.expect.i1(i1 {cond}, i1 {self.rng.choice(['true', 'false'])})")
        self.emit(f"br i1 {cond}, label %{yes}, label %{no}")

    def phi(self, kind, ways):
        return self.make(f"phi {kind} " + ", ".join(f"[ {v}, label %{at} ]" for v, at in ways))

    def side(self, label, to):
        """An arm: empty, or with something of its own."""
        self.start(label)
        if self.rng.random() < .25:
            self.assign()
        self.jump(to)

    def here(self):
        """A block of its own, so that a phi can name it."""
        name = self.label()
        self.jump(name)
        self.start(name)
        return name

    # The shapes

    def choices(self):
        """A test that picks one of two constants, a constant and a value, or the lesser of two values."""
        rng, kind = self.rng, self.rng.choice(["i1", "i1", "double"] + KINDS)
        order = kind in KINDS and rng.random() < .4
        x, y = (self.small(kind), self.small(kind)) if order else (None, None)
        cond = self.make(f"icmp {rng.choice(ORDERS)} {kind} {x}, {y}") if order else self.truth()
        head = self.here()
        yes, no, end = self.label(), self.label(), self.label()
        arms = rng.choice([(yes, no), (yes, end), (end, no)])
        self.branch(cond, *arms)
        ways = []
        for arm in arms:
            if arm != end:
                self.side(arm, end)
            ways.append(arm if arm != end else head)
        self.start(end)

        def pick():
            if kind == "double":
                return rng.choice(["1.0", "0.0", "-0.0", "2.5"])
            if kind == "i1":
                return rng.choice(["true", "false", cond])
            return rng.choice(["0", "0", "1", "4", str(1 << (int(kind[1:]) - 2)), self.constant(kind)])
        values = rng.sample([x, y], 2) if order else [pick(), pick()]
        phis = [(kind, self.phi(kind, zip(values, ways)))]
        if rng.random() < .25:
            phis.append(("i32", self.phi("i32", zip([str(rng.randint(-3, 9)), str(rng.randint(-3, 9))], ways))))
        for k, v in phis:
            self.keep(k, v)
        if rng.random() < .3:
            self.keep("i1", cond)
        if kind not in ("double", "i1") and rng.random() < .5:  # a compare of what was picked
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} {kind} {phis[0][1]}, {rng.choice([values[0], values[1]] if not order else ['0', '1'])}"))

    def clamps(self):
        """The lesser or greater of two, taken of what the one before it gave: each choice stands on the last."""
        rng, kind = self.rng, self.rng.choice(KINDS)
        v = self.small(kind)
        for _ in range(rng.randint(2, 4)):
            other = self.small(kind) if rng.random() < .7 else self.constant(kind)
            cond = self.make(f"icmp {rng.choice(ORDERS)} {kind} {v}, {other}")
            head = self.here()
            yes, no, end = self.label(), self.label(), self.label()
            arms = rng.choice([(yes, no), (yes, end), (end, no)])
            self.emit(f"br i1 {cond}, label %{arms[0]}, label %{arms[1]}")
            for arm in arms:
                if arm != end:
                    self.start(arm)
                    self.jump(end)
            self.start(end)
            v = self.phi(kind, zip(rng.sample([v, other], 2), [arm if arm != end else head for arm in arms]))
            if rng.random() < .2:
                self.keep(kind, v)
        self.keep(kind, v)

    def bump(self):
        """One more or one less when a bit is set, or when it is not, by a checked sum that raises."""
        rng, n = self.rng, self.rng.choice([32, 64])
        x = self.integer(n, 1) if rng.random() < .5 else self.small(f"i{n}")
        cond = self.make(f"icmp {rng.choice(['eq', 'ne'])} i{n} {self.make(f'and i{n} {self.integer(n, 1)}, {rng.choice([1, 2, 8])}')}, 0")
        arm, bypass, fine, bad, join = [self.label() for _ in range(5)]
        self.emit(f"br i1 {cond}, label %{arm}, label %{bypass}" if rng.random() < .5 else f"br i1 {cond}, label %{bypass}, label %{arm}")
        self.start(arm)
        pair = self.make(f"intrinsic llvm.{rng.choice(['sadd', 'uadd', 'ssub', 'usub'])}.with.overflow.i{n}(i{n} {x}, i{n} {rng.choice([1, 1, 1, 1, 2])})")
        v, over = self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 0"), self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1")
        self.emit(f"br i1 {self.make(f'intrinsic llvm.expect.i1(i1 {over}, i1 false)')}, label %{bad}, label %{fine}")
        self.start(bad)
        self.raising()
        self.start(fine)
        self.jump(join)
        self.start(bypass)
        self.jump(join)
        self.start(join)
        self.keep(f"i{n}", self.phi(f"i{n}", [(v, fine), (x, bypass)]))

    def type_ends(self):
        """An interval one of whose ends is an end of the type, or one past it, or the half of the unsigned order."""
        rng, kind = self.rng, self.rng.choice(KINDS[:4] + ["i64", "i64"])
        n = code.bits(kind)
        x, sign = self.small(kind) if rng.random() < .3 else self.make(f"xor {kind} {self.integer(n, 1)}, {self.variable(kind)}"), rng.choice("su")
        half = 1 << (n - 1)
        ends = [-half, -half + 1, half - 2, half - 1] if sign == "s" else [0, 1, half - 1, half - 1, -half, -2, -1]
        low, high = rng.choice(ends), rng.choice(ends)
        if rng.random() < .6:
            low, high = rng.choice([(low, rng.choice([-1, -9])), (rng.randint(0, 40), high)])
        pairs = [(f"{sign}{rng.choice(['gt', 'ge'])}", low), (f"{sign}{rng.choice(['lt', 'le'])}", high)]
        rng.shuffle(pairs)
        opposite = {"gt": "le", "ge": "lt", "lt": "ge", "le": "gt"}
        out, end = self.label(), self.label()
        for order, limit in pairs:
            on = self.label()
            if rng.random() < .5:
                self.emit(f"br i1 {self.make(f'icmp {order} {kind} {x}, {limit}')}, label %{on}, label %{out}")
            else:
                self.emit(f"br i1 {self.make(f'icmp {sign}{opposite[order[1:]]} {kind} {x}, {limit}')}, label %{out}, label %{on}")
            self.start(on)
        self.keep("i32", "5")
        self.jump(end)
        self.start(out)
        self.keep("i32", "9")
        self.jump(end)
        self.start(end)

    def widened_pair(self):
        """Two values compared as wider ones, each widened its own way, and behind that in an order of their own."""
        rng, n = self.rng, self.rng.choice([8, 16, 32])
        w = rng.choice([w for w in (16, 32, 64) if w > n])
        a, b = self.integer(n, 1), self.integer(n, 1)
        ways = rng.choice([("sext", "sext"), ("sext", "zext"), ("zext", "sext"), ("zext", "zext")])
        wide = [self.make(f"{way} i{n} {v} to i{w}") for way, v in zip(ways, (a, b))]
        on, end = self.label(), self.label()
        self.emit(f"br i1 {self.make(f'icmp {rng.choice(ORDERS)} i{w} {wide[0]}, {wide[1]}')}, " + ", ".join(f"label %{name}" for name in rng.sample([on, end], 2)))
        self.start(on)
        for _ in range(2):
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS + ['eq'])} i{n} {a}, {b}"))
        self.jump(end)
        self.start(end)

    def element_loop(self):
        """Elements copied or set one by one under a check of the index: against the end of its type, or against a nearer number."""
        rng, kind = self.rng, self.rng.choice(["i32", "i64"])
        n, element = code.bits(kind), rng.choice([8, 32, 64])
        size = element // 8
        most = {8: 60, 32: 24, 64: 16}[element]
        bound = self.make(f"add {kind} {self.make(f'and {kind} {self.integer(n, 1)}, 7')}, {most - 8}")
        limit = (1 << (n - 1)) - 1 if rng.random() < .5 else rng.randrange(0, most + 4)
        before = self.here()
        head, inner, copy, end, bad = [self.label() for _ in range(5)]
        i = self.fresh()
        i2 = f"%n{self.seed}.{self.names}"
        a, b = rng.randrange(0, 12) * 8, rng.randrange(26, 38) * 8 + rng.choice([0, 0, 0, 3])
        here, there = [self.make(f"getelementptr inbounds i8, ptr %m, i64 {k}") for k in rng.sample([a, b], 2)]
        checked = rng.random() < .8
        self.jump(head)
        self.start(head)
        self.emit(f"{i} = phi {kind} [ 0, label %{before} ], [ {i2}, label %{copy} ]")
        self.emit(f"""br i1 {self.make(f"icmp {rng.choice(['slt', 'ult', 'ult'])} {kind} {i}, {bound}")}, label %{inner if checked else copy}, label %{end}""")
        if checked:
            self.start(inner)
            self.emit(f"br i1 {self.make(f'icmp ugt {kind} {i}, {limit}')}, label %{bad}, label %{copy}")
        self.start(copy)
        wide = self.make(f"{rng.choice(['sext', 'zext'])} i32 {i} to i64") if n == 32 else i
        to = self.make(f"getelementptr inbounds i{element}, ptr {there}, i64 {wide}")
        if rng.random() < .7:
            self.emit(f"""store i{element} {self.make(f"load i{element}, ptr {self.make(f'getelementptr inbounds i{element}, ptr {here}, i64 {wide}')}, align 1")}, ptr {to}, align 1""")
        else:
            self.emit(f"store i{element} {rng.choice(['0', '-1', '7'])}, ptr {to}, align 1")
        self.emit(f"{i2} = add {kind} {i}, 1")
        self.jump(head)
        if checked:
            self.start(bad)
            self.raising()
        self.start(end)

    def nest(self):
        """More loops one in another than anybody writes, of a turn or two each, with values from outside read in the innermost."""
        rng, depth = self.rng, self.rng.randint(8, 24)
        outside = [self.integer(32, 1) for _ in range(rng.randint(1, 4))]
        open_loops = []
        for level in range(depth):
            before = self.here()
            head, inner, latch, end = [self.label() for _ in range(4)]
            self.jump(head)
            self.start(head)
            i, i2 = self.fresh(), f"%n{self.seed}.{self.names}"
            self.emit(f"{i} = phi i32 [ 0, label %{before} ], [ {i2}, label %{latch} ]")
            self.emit(f"br i1 {self.make(f'icmp slt i32 {i}, {2 if rng.random() < .15 else 1}')}, label %{inner}, label %{end}")
            self.start(inner)
            if rng.random() < .1:
                self.keep("i32", self.make(f"add i32 {i}, {rng.choice(outside)}"))
            open_loops.append((head, latch, end, i, i2))
        for v in outside:
            self.keep("i32", self.make(f"xor i32 {v}, {rng.choice([o[3] for o in open_loops])}"))
        if rng.random() < .3:
            self.emit("call void (ptr, i64) @poke(ptr %m, i64 4)")
        for head, latch, end, i, i2 in reversed(open_loops):
            self.jump(latch)
            self.start(latch)
            self.emit(f"{i2} = add nsw i32 {i}, 1")
            self.jump(head)
            self.start(end)
            if rng.random() < .1:
                self.keep("i32", rng.choice(outside))

    def compare_choice(self):
        """A compare of a widened truth value, or of a select, with a number."""
        rng, kind = self.rng, self.rng.choice(KINDS)
        cond = self.truth()
        if rng.random() < .5:
            v = self.make(f"{rng.choice(['zext', 'zext', 'sext'])} i1 {cond} to {kind}")
        else:
            v = self.make(f"select i1 {cond}, {kind} {self.constant(kind)}, {kind} {self.constant(kind)}")
        for _ in range(rng.randint(1, 2)):
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} {kind} {v}, {rng.choice(['0', '1', '-1', self.constant(kind)])}"))
        if rng.random() < .3:
            self.keep(kind, v)

    def wraps(self):
        """`x < 0 ? x + n : x`, or nearly that."""
        rng, kind = self.rng, self.rng.choice(["i32", "i32", "i64", "i64", "i16", "i128"])
        x = self.small(kind)
        asked = x if rng.random() < .85 else self.small(kind)
        if kind == "i32" and rng.random() < .3:
            own = asked == x
            asked = self.make(f"sext i32 {asked} to i64")
            self.widened.add(asked)
        else:
            own = asked == x
        order = rng.choice(["slt"] * 4 + ["sge"] * 3 + ["sle"])
        test = self.make(f"icmp {order} {'i64' if kind == 'i32' and asked.startswith('%') and asked in self.widened else kind} {asked}, {rng.choice(['0'] * 9 + ['1'])}")
        n = rng.choice(["10", "4"]) if rng.random() < .7 else self.make(f"and {kind} {self.value(kind)}, 15")
        head = self.here()
        below, on, other = self.label(), self.label(), self.label()
        sides = [below, rng.choice([on, other])]
        turned = (order == "sge") != (rng.random() < .1)
        if turned:
            sides.reverse()
        self.branch(test, *sides)
        self.start(below)
        flag = "nuw " if rng.random() < .3 else "nsw " if rng.random() < .3 and n[0] != "%" else ""
        base = x if rng.random() < .85 else self.small(kind)
        # What is said not to wrap may not: the number added to is no greater than 1 where the test is asked the right way round.
        if flag == "nuw " or base != x or not own or turned != (order == "sge"):
            flag = ""
        s = self.make(f"add {flag}{kind} " + ", ".join(rng.sample([base, n], 2)))
        if rng.random() < .2:
            self.keep(kind, s)
        self.jump(on)
        came = [(s, below), (rng.choice([x] * 9 + ["3"]), head)]
        if other in sides:
            self.start(other)
            if rng.random() < .3:
                self.assign()
            elif rng.random() < .5:  # something the way does besides, that the join has no phi of
                self.emit(f"store i32 {self.integer(32, 0)}, ptr {self.address(32)}, align 1")
            self.jump(on)
            came[1] = (came[1][0], other)
        self.start(on)
        at = self.phi(kind, came)
        second = self.phi("i32", [("1", came[0][1]), ("2", came[1][1])]) if rng.random() < .15 else None
        if second:
            self.keep("i32", second)
        self.keep(kind, at)
        if rng.random() < .5:
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS)} {kind} {at}, {rng.choice([0, 4, 10])}"))

    def ranges(self):
        """Two compares of one value, each read again behind both or not, and values the way out picks."""
        rng, kind = self.rng, self.rng.choice(KINDS)
        if rng.random() < .25:  # a product of two that are known from end to end, one of them less than zero: its least is no product of the leasts
            n = rng.choice([8, 16, 32])
            half = {8: 15, 16: 255, 32: 65535}[n]
            up, down = self.make(f"and i{n} {self.integer(n, 1)}, {rng.choice([half, half, 7])}"), self.make(f"and i{n} {self.integer(n, 1)}, {rng.choice([half, 3])}")
            down = self.make(f"sub i{n} {down}, {rng.choice([half + 1, 4])}")
            pair = self.make(f"intrinsic llvm.smul.with.overflow.i{n}(i{n} {up}, i{n} {down})")
            self.keep("i1", self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1"))
            self.keep("i1", self.make(f"icmp slt i{n} {self.make(f'extractvalue {{ i{n}, i1 }} {pair}, 0')}, {rng.choice([-9, -20, -100])}"))
        x = self.small(kind)
        low = rng.randint(-3, 9)
        high = low + rng.randint(-1, 20)
        pairs = [(rng.choice(["sge", "sgt", "slt", "sle"]), low), (rng.choice(["sge", "sgt", "slt", "sle"]), high)]
        if rng.random() < .4:
            pairs = [(rng.choice(["uge", "ugt", "ult", "ule"]), abs(low)), (rng.choice(["uge", "ugt", "ult", "ule"]), abs(high))]
        if rng.random() < .1:
            pairs[1] = (rng.choice(ORDERS), high)
        if rng.random() < .15:  # the ends of the type
            n = code.bits(kind)
            pairs = [(order, rng.choice([(1 << (n - 1)) - 1, -(1 << (n - 1)), -1, 0, (1 << (n - 1)) - 2])) for order, _ in pairs]
        rng.shuffle(pairs)
        first = self.make(f"icmp {pairs[0][0]} {kind} {x}, {pairs[0][1]}")
        head = self.here()
        more, into, out, near, far = [self.label() for _ in range(5)]
        inside = pairs[0][0][1] == "g"  # the side a test of an interval goes on from
        inside = inside if rng.random() < .85 else not inside
        a, b = (near if rng.random() < .3 else out), (far if rng.random() < .3 else out)
        self.branch(first, *((more, a) if inside else (a, more)))
        self.start(more)
        if rng.random() < .1:
            self.assign()
        z = x if rng.random() < .93 else self.small(kind)
        second = self.make(f"icmp {pairs[1][0]} {kind} {z}, {pairs[1][1]}")
        inner = pairs[1][0][1] == "g" if rng.random() < .85 else pairs[1][0][1] != "g"
        self.branch(second, *((into, b) if inner else (b, into)))
        ways = [(head, a), (more, b)]
        for k, (name, at) in enumerate([(near, a), (far, b)]):
            if at == name:
                self.side(name, out)
                ways[k] = (name, name)
        end = self.label()
        self.start(into)
        for _ in range(rng.randint(0, 2)):
            self.keep("i1", rng.choice([first, second, self.make(f"or i1 {first}, {second}")]))
        self.keep(kind, x)
        self.jump(end)
        self.start(out)
        same = rng.randint(0, 3)
        picked = self.phi("i32", [(str(same), ways[0][0]), (str(same if rng.random() < .6 else same + 1), ways[1][0])])
        self.keep("i32", picked)
        if rng.random() < .3:
            self.keep("i1", first)
        self.jump(end)
        self.start(end)

    def tags(self):
        """What a method that may answer with nothing leaves: a tag known on some ways in, and the value beside it."""
        rng, kind = self.rng, self.rng.choice(KINDS + ["double"])
        tag = rng.choice(["i32", "i8", "i1", "i64", "i128"])
        join, yes, no, end = [self.label() for _ in range(4)]
        ways, count = [], rng.randint(2, 4)
        marks = ["true", "false"] if tag == "i1" else ["0", "85", "7"]
        for k in range(count - 1):
            name, on = self.label(), self.label()
            self.branch(self.truth(), name, on)
            self.start(name)
            v = self.value(kind)
            t = rng.choice(marks) if rng.random() < .8 else self.value(tag)
            w = self.integer(32, 1)
            last = self.here()
            self.jump(join)
            ways.append((last, t, v, w))
            self.start(on)
        v, w, t = self.value(kind), self.integer(32, 1), rng.choice(marks)
        last = self.here()
        self.jump(join)
        ways.append((last, t, v, w))
        self.start(join)
        t = self.phi(tag, [(way[1], way[0]) for way in ways])
        v = self.phi(kind, [(way[2], way[0]) for way in ways])
        w = self.phi("i32", [(way[3], way[0]) for way in ways])
        if rng.random() < .15:
            self.assign()
        test = self.make(f"icmp {rng.choice(['eq', 'ne', 'ne', 'ugt'] if tag != 'i1' else ['eq', 'ne'])} {tag} {t}, {'false' if tag == 'i1' else rng.choice(['0', '0', '85'])}")
        if rng.random() < .3:
            test = self.make(f"xor i1 {test}, true")
        if rng.random() < .2:
            test = self.make(f"intrinsic llvm.expect.i1(i1 {test}, i1 false)")
        self.emit(f"br i1 {test}, label %{yes}, label %{no}")
        self.start(yes)
        self.keep(kind, v)
        if rng.random() < .3:
            self.keep("i1", test)
        self.jump(end)
        self.start(no)
        if rng.random() < .6:
            self.keep("i32", w)
        if rng.random() < .2:
            self.keep(tag, t)
        self.jump(end)
        self.start(end)
        for k, late in (("i32", w), (kind, v), (tag, t)):
            if rng.random() < .15:
                self.keep(k, late)

    def dispatch(self):
        """One value asked for its number again and again, as a call on many classes is: arms shared, constants met twice, and behind the
        tests nothing, work, or whether the number is in a range."""
        rng, kind = self.rng, self.rng.choice(["i8", "i32", "i32", "i64"])
        low = rng.choice([0, 0, -3, 40])
        x = self.make(f"add {kind} {self.make(f'and {kind} {self.value(kind)}, 15')}, {low}")
        join, ways, hops = self.label(), [], []
        same = str(rng.randint(-2, 5))

        def read():
            return same if rng.random() < .85 else str(rng.randint(-2, 5))
        at = self.here()
        for _ in range(rng.randint(2, 9)):
            on, number = self.label(), low + rng.randrange(16)
            asked = self.make(f"icmp eq {kind} " + (f"{x}, {number}" if rng.random() < .7 else f"{number}, {x}"))
            if rng.random() < .1:
                self.keep("i1", asked)
            if rng.random() < .4:
                self.emit(f"br i1 {asked}, label %{join}, label %{on}")
                ways.append((read(), at))
            else:
                hop = self.label()
                self.emit(f"br i1 {asked}, label %{hop}, label %{on}")
                hops.append((hop, rng.random() < .3))
            self.start(on)
            at = on
        if rng.random() < .35:
            place = self.make(f"getelementptr inbounds i32, ptr %m, i64 {rng.randrange(64)}")
            self.emit(f"store i32 {self.make(f'add i32 {self.value('i32')}, {rng.randint(1, 9)}')}, ptr {place}, align 4")
            at = self.here()
        if rng.random() < .7:
            ends = sorted((low + rng.choice([0, 0, rng.randrange(16)]), low + rng.choice([15, 15, rng.randrange(16)])))
            both = [self.make(f"icmp {o} {kind} {x}, {end}") for o, end in zip(rng.choice([("sge", "sle"), ("sgt", "slt")]), ends)]
            rng.shuffle(both)
            inside, out = self.make(f"and i1 {both[0]}, {both[1]}"), self.label()
            self.emit(f"br i1 {inside}, label %{join}, label %{out}")
            ways.append((read(), at))
            self.start(out)
            self.assign()
            at = self.here()
        self.jump(join)
        ways.append((read(), at))
        for hop, works in hops:
            self.start(hop)
            if works:
                self.keep("i32", str(rng.randint(1, 9)))
            self.jump(join)
            ways.append((read(), hop))
        self.start(join)
        self.keep("i32", self.phi("i32", ways))

    def spans(self):
        """Whether a value lies between two others, or outside them, as one truth."""
        rng, kind = self.rng, self.rng.choice(["i8", "i16", "i32", "i64"])
        x = self.small(kind)
        bits = int(kind[1:])
        edge = lambda: rng.choice([0, 1, 4, 31, -1, -3, (1 << (bits - 1)) - 1, -(1 << (bits - 1)), rng.randint(-40, 100)])
        sign = rng.choice("su")
        low, high = self.make(f"icmp {sign}{rng.choice(['ge', 'gt'])} {kind} {x}, {edge()}"), self.make(f"icmp {sign if rng.random() < .9 else 'u'}{rng.choice(['le', 'lt'])} {kind} {x}, {edge()}")
        both = [low, high] if rng.random() < .5 else [high, low]
        self.keep("i1", self.make(f"{rng.choice(['and', 'or'])} i1 {both[0]}, {both[1]}"))
        if rng.random() < .2:
            self.keep("i1", low)

    def again(self):
        """One truth value asked, forgotten in a run of blocks that all ways take, and asked again, up to three times over."""
        rng = self.rng
        cond = self.truth()
        kept = []
        for turn in range(rng.randint(2, 4)):
            yes, no, join = [self.label() for _ in range(3)]
            arms = rng.choice([(yes, no), (yes, no), (yes, join), (join, no)])
            head = self.here()
            self.emit(f"br i1 {cond}, label %{arms[0]}, label %{arms[1]}")
            kind, ways = rng.choice(KINDS[:4] + ["double"]), []
            for arm in arms:
                if arm == join:
                    ways.append((rng.choice(["1.0", "2.0"]) if kind == "double" else self.constant(kind), head))
                    continue
                self.start(arm)
                for k, v in kept:
                    if rng.random() < .6:
                        self.keep(k, v)
                v = self.value(kind)
                if rng.random() < .3:
                    self.assign()
                ways.append((v, self.here()))
                self.jump(join)
            self.start(join)
            v = self.phi(kind, ways)
            kept = [(kind, v)]
            if rng.random() < .3:
                self.emit(f"call void (ptr, i64) @poke(ptr %m, i64 {turn})")
            for _ in range(rng.randint(0, 2)):  # blocks between the join and the next test
                if rng.random() < .4:
                    n = rng.choice([32, 64])
                    pair = self.make(f"intrinsic llvm.sadd.with.overflow.i{n}(i{n} {self.integer(n, 0)}, i{n} {rng.choice([1, 2])})")
                    s, over = self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 0"), self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1")
                    fine = self.label()
                    bad = self.label()
                    self.emit(f"br i1 {over}, label %{bad}, label %{fine}")
                    self.start(bad)
                    if rng.random() < .5:
                        self.emit(f"ret i64 {-20 - turn}")
                    else:
                        out = self.label()
                        self.jump(out)
                        self.start(out)
                        self.emit("ret i64 -30")
                    self.start(fine)
                    kept.append((f"i{n}", s))
                else:
                    if rng.random() < .5:
                        self.assign()
                    self.here()
            if rng.random() < .3:
                for k, v in kept:
                    self.keep(k, v)

    def words(self):
        """A slot of a number and two words, written as one type and read as another, by its parts and whole."""
        rng = self.rng
        slot, area = self.own_slot("%P"), 8
        self.emit(f"intrinsic llvm.memset.p0.i64(ptr {slot}, i8 0, i64 24, i1 false)")
        types = ["i8", "i16", "i32", "i64", "double", "i1", "i128"]
        for _ in range(rng.randint(1, 4)):
            kind = rng.choice(types)
            size = max(1, code.bits(kind) // 8)
            offset = area + (rng.randrange(0, 16 // size) * size if rng.random() < .85 else rng.randrange(0, 17 - size))
            v = self.value(kind)
            if rng.random() < .5:
                other = self.label()
                on = self.label()
                self.emit(f"br i1 {self.truth()}, label %{other}, label %{on}")
                self.start(other)
                self.emit(f"store {kind} {v}, ptr {self.make(f'getelementptr inbounds i8, ptr {slot}, i64 {offset}')}, align 1")
                self.jump(on)
                self.start(on)
            else:
                self.emit(f"store {kind} {v}, ptr {self.make(f'getelementptr inbounds i8, ptr {slot}, i64 {offset}')}, align 1")
        if rng.random() < .5:
            self.emit(f"store i32 {self.integer(32, 1)}, ptr {slot}, align 8")
        read = slot
        if rng.random() < .35:
            read = self.own_slot("%P")
            self.emit(f"intrinsic llvm.memcpy.p0.p0.i64(ptr {read}, ptr {slot}, i64 24, i1 false)")
        if rng.random() < .3:
            whole = self.make(f"load %P, ptr {read}, align 8")
            self.keep("i64", self.make(f"extractvalue [2 x i64] {self.make(f'extractvalue %P {whole}, 1')}, {rng.randrange(2)}"))
            self.keep("i32", self.make(f"extractvalue %P {whole}, 0"))
        for _ in range(rng.randint(1, 4)):
            kind = rng.choice(["i8", "i16", "i32", "i64", "i64", "i128"])
            size = code.bits(kind) // 8
            offset = area + (rng.randrange(0, 16 // size) * size if rng.random() < .85 else rng.randrange(0, 17 - size))
            self.keep(kind, self.make(f"load {kind}, ptr {self.make(f'getelementptr inbounds i8, ptr {read}, i64 {offset}')}, align 1"))
        self.keep("i32", self.make(f"load i32, ptr {read}, align 8"))

    def twins(self):
        """A slot copied into another, all of it or a part, and either of the two written before both are read."""
        rng, words = self.rng, self.rng.choice([1, 2, 3, 4])
        a, b = self.own_slot(f"[{words} x i64]"), self.own_slot(f"[{words} x i64]")

        def word(slot, k):
            return self.make(f"getelementptr inbounds i8, ptr {slot}, i64 {8 * k}")
        for k in range(words):
            self.emit(f"store i64 {self.integer(64, 1)}, ptr {word(a, k)}, align 8")
        part = words if rng.random() < .6 else rng.randint(1, words)
        if part < words:
            self.emit(f"intrinsic llvm.memset.p0.i64(ptr {b}, i8 {rng.choice([0, 1])}, i64 {8 * words}, i1 false)")
        self.emit(f"intrinsic llvm.memcpy.p0.p0.i64(ptr {b}, ptr {a}, i64 {8 * part}, i1 false)")
        if rng.random() < .6:
            self.emit(f"store i64 {self.integer(64, 1)}, ptr {word(rng.choice([a, b]), rng.randrange(words))}, align 8")
        if rng.random() < .3:
            self.emit("call void (ptr, i64) @poke(ptr %m, i64 2)")
        for slot in rng.sample([a, b], 2):
            if rng.random() < .85:
                self.keep("i64", self.make(f"load i64, ptr {word(slot, rng.randrange(words))}, align 8"))

    def recurring(self):
        """A value a loop makes out of itself: by a remainder, a product or a checked sum, with a sign or without, and what is asked of it."""
        rng, kind = self.rng, self.rng.choice(["i32", "i32", "i64", "i16"])
        n = code.bits(kind)
        by, step = rng.choice([2, 3, 7, 10, 1021]), rng.choice([1, -1, 2, -3, 5, -7, 127])
        first = rng.choice(["0", "1", str(by - 1), str(-by), self.make(f"srem {kind} {self.value(kind)}, {by}"), self.value(kind)])
        turns = rng.randint(1, 9)
        before = self.here()
        head, inner, latch, end = [self.label() for _ in range(4)]
        self.jump(head)
        self.start(head)
        x, i = self.fresh(), self.fresh()
        x2, i2 = f"%s{self.seed}.{self.names}", f"%n{self.seed}.{self.names}"
        self.emit(f"{x} = phi {kind} [ {first}, label %{before} ], [ {x2}, label %{latch} ]")
        self.emit(f"{i} = phi i32 [ 0, label %{before} ], [ {i2}, label %{latch} ]")
        self.emit(f"br i1 {self.make(f'icmp slt i32 {i}, {turns}')}, label %{inner}, label %{end}")
        self.start(inner)
        v = x
        if rng.random() < .4:
            name = rng.choice(["sadd", "ssub", "smul"])
            far = rng.random() < .3  # over the end of the type within a few turns
            pair = self.make(f"intrinsic llvm.{name}.with.overflow.{kind}({kind} {v}, {kind} {((1 << (n - 2)) + 5) // (1 if name != 'smul' else 1 << (n // 2)) if far else rng.choice([step, 3, 40])})")
            over = self.make(f"extractvalue {{ {kind}, i1 }} {pair}, 1")
            v = self.make(f"extractvalue {{ {kind}, i1 }} {pair}, 0")
            if rng.random() < .75:
                bad, on = self.label(), self.label()
                self.emit(f"br i1 {over}, label %{bad}, label %{on}")
                self.start(bad)
                self.raising()
                self.start(on)
            else:
                self.keep("i1", over)
        else:
            far = False
            v = self.make(f"{rng.choice(['add', 'mul', 'sub', 'xor'])} {kind} {v}, {step}")
        if rng.random() < (.3 if far else .75):
            v = self.make(f"{rng.choice(['srem', 'srem', 'urem'])} {kind} {v}, {by}")
        if rng.random() < .3:
            v = self.make(f"add {kind} {v}, {rng.choice([1, by])}")
        for _ in range(rng.randint(1, 2)):
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS)} {kind} {rng.choice([x, v])}, {rng.choice([0, 0, -1, 1, by, by - 1, -by])}"))
        if rng.random() < .5:
            self.keep(kind, self.make(f"{rng.choice(['srem', 'sdiv', 'sdiv'])} {kind} {rng.choice([x, v])}, {rng.choice([2, 3, 4, 10])}"))
        self.jump(latch)
        self.start(latch)
        self.emit(f"{x2} = add {kind} {v}, 0")
        self.emit(f"{i2} = add nsw i32 {i}, 1")
        self.jump(head)
        self.start(end)
        self.keep(kind, x)

    def slot_phis(self):
        """The address of one of two slots, picked by a branch, written before that or between, and read."""
        rng = self.rng
        kind = rng.choice(["%Q", "%Q", "i64", "%R"])
        a, b = self.own_slot(kind), self.own_slot(kind)
        size = {"%Q": 16, "i64": 8, "%R": 24}[kind]
        for s in (a, b):
            self.emit(f"intrinsic llvm.memset.p0.i64(ptr {s}, i8 {rng.choice([0, 0, 1])}, i64 {size}, i1 false)")
            self.emit(f"store i64 {self.integer(64, 1)}, ptr {s}, align 8")
        yes, no, end = self.label(), self.label(), self.label()
        self.emit(f"br i1 {self.truth()}, label %{yes}, label %{no}")
        self.start(yes)
        if rng.random() < .3:
            self.emit(f"store i64 {self.integer(64, 1)}, ptr {rng.choice([a, b])}, align 8")
        self.jump(end)
        self.start(no)
        self.jump(end)
        self.start(end)
        p = self.phi("ptr", [(a, yes), (b, no)])
        if rng.random() < .3:
            self.emit(f"store i64 {self.integer(64, 0)}, ptr {rng.choice([a, b, p])}, align 8")
        if rng.random() < .2:
            self.emit(f"call void (ptr, i64) @poke(ptr %m, i64 1)")
        if kind == "i64":
            self.keep("i64", self.make(f"load i64, ptr {p}, align 8"))
            return
        whole = self.make(f"load {kind}, ptr {p}, align 8")
        if kind == "%R":
            self.keep("i32", self.make(f"extractvalue %Q {self.make(f'extractvalue %R {whole}, 0')}, 1"))
        else:
            self.keep("i64", self.make(f"extractvalue %Q {whole}, 0"))
            self.keep("i16", self.make(f"extractvalue %Q {whole}, 2"))

    def structs(self):
        """A struct made a part at a time on each way, joined, taken apart, stored and loaded whole."""
        rng = self.rng
        yes, no, end, ways = self.label(), self.label(), self.label(), []
        self.emit(f"br i1 {self.truth()}, label %{yes}, label %{no}")
        for name in (yes, no):
            self.start(name)
            s = rng.choice(["zeroinitializer", "zeroinitializer", self.make(f"load %Q, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 60) * 8}')}, align {rng.choice([1, 2, 4, 8])}")])
            for k, kind in enumerate(["i64", "i32", "i16", "i8"]):
                if rng.random() < .7 or k == 0:
                    s = self.make(f"insertvalue %Q {s}, {kind} {self.value(kind)}, {k}")
            ways.append((s, self.here()))
            self.jump(end)
        self.start(end)
        s = self.phi("%Q", ways)
        if rng.random() < .4:
            at = self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 60) * 8}")
            for k, kind, offset in ((0, "i64", 0), (1, "i32", 8), (2, "i16", 12), (3, "i8", 14)):
                self.emit(f"store {kind} {self.make(f'extractvalue %Q {s}, {k}')}, ptr {self.make(f'getelementptr inbounds i8, ptr {at}, i64 {offset}')}, align 1")
        else:
            slot = self.own_slot("%Q")
            self.emit(f"store %Q {s}, ptr {slot}, align 8")
            if rng.random() < .4:
                self.emit(f"store i32 {self.integer(32, 1)}, ptr {self.make(f'getelementptr inbounds i8, ptr {slot}, i64 8')}, align 8")
            s = self.make(f"load %Q, ptr {slot}, align 8")
        for k, kind in enumerate(["i64", "i32", "i16", "i8"]):
            if rng.random() < .6:
                self.keep(kind, self.make(f"extractvalue %Q {s}, {k}"))

    def narrow(self):
        """Operations on widened values of which the low part alone is read, masks, shifts there and back, and tests of one bit."""
        rng = self.rng
        n = rng.choice([8, 16, 32])
        wide = rng.choice([w for w in (16, 32, 64, 128) if w > n])
        roll = rng.random()
        ext = lambda: self.make(f"{rng.choice(['sext', 'zext'])} i{n} {self.integer(n, 1)} to i{wide}")
        if roll < .35:
            op = rng.choice(["add", "sub", "mul", "and", "or", "xor", "shl", "lshr", "ashr"])
            other = str(rng.randrange(0, n)) if op in ("shl", "lshr", "ashr") else ext() if rng.random() < .5 else self.constant(f"i{wide}")
            v = self.make(f"{op} i{wide} {ext()}, {other}")
            if rng.random() < .5:
                v = self.make(f"and i{wide} {v}, {rng.choice([255, (1 << n) - 1, (1 << (n - 1)) - 1, 1 << (n - 1)])}")
            self.keep(f"i{n}", self.make(f"trunc i{wide} {v} to i{n}"))
            if rng.random() < .3:
                self.keep(f"i{wide}", v)
        elif roll < .4:  # widened further than it is read, and words put together of parts of which a shift drops some
            small, wide = rng.choice([(8, 32), (8, 64), (16, 64), (8, 128), (32, 128), (16, 128)])
            v = self.make(f"{rng.choice(['sext', 'zext'])} i{small} {self.integer(small, 1)} to i{wide}")
            between = rng.choice([w for w in INTS if small < w < wide])
            self.keep(f"i{between}", self.make(f"trunc i{wide} {v} to i{between}"))
        elif roll < .47:
            w = rng.choice([32, 64])
            parts = [self.make(f"zext i{k} {self.integer(k, 1)} to i{w}") for k in (rng.choice([8, 16]), rng.choice([8, 16]))]
            v = self.make(f"or i{w} " + ", ".join(rng.sample([parts[0], self.make(f"shl i{w} {parts[1]}, {rng.choice([4, 8, 16])}")], 2)))
            self.keep(f"i{w}", self.make(f"lshr i{w} {v}, {rng.choice([2, 4, 8, 12, 16])}"))
        elif roll < .55:
            w = rng.choice([32, 64, 128])
            x = self.value(f"i{w}")
            k = rng.randrange(1, w)
            back = k if rng.random() < .6 else rng.randrange(w)
            v = self.make(f"{rng.choice(['shl', 'lshr', 'ashr'])} i{w} {x}, {k}")
            v = self.make(f"{rng.choice(['shl', 'lshr', 'ashr'])} i{w} {v}, {back}")
            if rng.random() < .5:
                v = self.make(f"and i{w} {v}, {self.constant(f'i{w}')}")
            self.keep(f"i{w}", v)
        elif roll < .85:
            w = rng.choice([8, 16, 32, 64, 128])
            x = self.value(f"i{w}")
            k = str(rng.randrange(w)) if rng.random() < .5 else self.make(f"and i{w} {self.value(f'i{w}', 0)}, {rng.choice([w - 1, w - 1, w - 1, w // 2 - 1, 3])}")
            if rng.random() < .5:
                v = self.make(f"""and i{w} {self.make(f"{rng.choice(['lshr', 'ashr'])} i{w} {x}, {k}")}, 1""")
            else:
                v = self.make(f"and i{w} {x}, {self.make(f'shl i{w} 1, {k}')}")
            test = self.make(f"icmp {rng.choice(['eq', 'ne'])} i{w} {v}, {rng.choice(['0', '0', '1'])}")
            if rng.random() < .5:
                yes, end = self.label(), self.label()
                self.emit(f"br i1 {test}, label %{yes}, label %{end}")
                self.start(yes)
                self.assign()
                self.jump(end)
                self.start(end)
            else:
                self.keep("i1", test)
            if rng.random() < .3:
                self.keep(f"i{w}", v)
            if rng.random() < .2:
                self.keep("i1", test)
        else:
            w = rng.choice([8, 16, 32, 64])
            large = rng.choice([1 << (w - 1), (1 << (w - 1)) + 9, (1 << w) - 3])  # with the top bit: negative for a signed operation
            v = self.make(f"{rng.choice(['udiv', 'urem', 'urem', 'sdiv', 'srem'])} i{w} {self.integer(w, 1)}, {rng.choice([1, 2, 3, 5, 7, large - (1 << w), large - (1 << w)])}")
            self.keep(f"i{w}", v)
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS)} i{w} {v}, {rng.choice([0, 1, 2, 5, 7, 15, 42, 51, 85, 127])}"))

    def own_halves(self):
        """One value on both sides of an operation, and a narrow result with whatever its wide register holds above, masked and widened."""
        rng, n = self.rng, self.rng.choice([32, 32, 64, 16])
        x = self.make(f"{rng.choice(['add', 'sub', 'mul'])} i{n} {self.integer(n, 1)}, {rng.choice(['7', '-1', self.integer(n, 0)])}")
        v = self.make(f"{rng.choice(['add', 'add', 'and', 'xor', 'or', 'sub', 'mul'])} i{n} {x}, {x}")
        if rng.random() < .5:
            self.keep("i1", self.make(f"icmp {rng.choice(['ne', 'eq', 'slt', 'sgt'])} i{n} {v}, 0"))
        else:
            self.keep(f"i{n}", v)
        masked = self.make(f"and i{n} {x}, {rng.choice([-8, -256, 2147483647 if n > 16 else 32767, 255, -2147483648 if n > 16 else -32768])}")
        if n < 64:
            self.keep("i64", self.make(f"{rng.choice(['sext', 'zext'])} i{n} {masked} to i64"))
        else:
            self.keep("i64", masked)
        if rng.random() < .6:
            self.keep(f"i{n}", x)

    def addresses(self):
        """Places reckoned from the block's start, a number and a scale, each read and written through a few times, one made of another."""
        rng = self.rng
        i = self.make(f"and i64 {self.integer(64, 1)}, {rng.choice([7, 15, 31])}")
        j = self.make(f"and i64 {self.integer(64, 1)}, 15")
        scale = rng.choice(["i8", "i16", "i32", "i64"])
        p = self.make(f"getelementptr inbounds {scale}, ptr %m, i64 {i}")
        q = self.make(f"getelementptr inbounds i8, ptr {rng.choice([p, '%m'])}, i64 {rng.choice([j, 8, 24])}")
        for _ in range(rng.randint(2, 5)):
            at, n = rng.choice([p, q]), rng.choice(INTS)
            if rng.random() < .3:
                at = self.make(f"getelementptr inbounds i8, ptr {at}, i64 {rng.choice([1, 8, 16])}")
            if rng.random() < .5:
                self.emit(f"store i{n} {self.integer(n, 0)}, ptr {at}, align 1")
            else:
                self.keep(f"i{n}", self.make(f"load i{n}, ptr {at}, align 1"))
        if rng.random() < .25:  # a sum of 32 bits that has wrapped: the index is its number, not the sum's
            few = self.make(f"and i32 {self.integer(32, 1)}, 7")
            most = self.make(f"or i32 {few}, 2147483640")
            wrapped = self.make(f"sext i32 {self.make(f'add i32 {most}, {rng.choice([8, 8, 12])}')} to i64")
            back = self.make("getelementptr i8, ptr %m, i64 2147483648")
            self.keep("i8", self.make(f"load i8, ptr {self.make(f'getelementptr i8, ptr {back}, i64 {wrapped}')}, align 1"))
        if rng.random() < .3:
            self.keep("i64", i)
        if rng.random() < .3:  # a place that is kept, and used from there
            kept = self.own_slot("[1 x i64]")
            self.emit(f"store ptr {rng.choice([p, q])}, ptr {kept}, align 8")
            if rng.random() < .5:
                self.assign()
            self.keep("i16", self.make(f"load i16, ptr {self.make(f'load ptr, ptr {kept}, align 8')}, align 1"))

    def widened_loads(self):
        """A narrow load, widened, compared with a wide value, a number or nothing."""
        rng, n = self.rng, self.rng.choice([8, 16, 32])
        w = rng.choice([w for w in (16, 32, 64) if w > n])
        m = self.make(f"load i{n}, ptr {self.address(n)}, align 1")
        x = self.make(f"{rng.choice(['sext', 'zext'])} i{n} {m} to i{w}")
        pair = [x, rng.choice([self.integer(w, 0), self.variable(f"i{w}"), "0", "0", "1"])]
        if rng.random() < .3:
            pair.reverse()
        self.keep("i1", self.make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} i{w} {pair[0]}, {pair[1]}"))
        if rng.random() < .2:
            self.keep(f"i{w}", x)

    def moves(self):
        """A copy whose two ranges may lie one over the other."""
        rng, size = self.rng, self.rng.choice([8, 16, 24, 40, 64, 65, 72, 96, 100, 128, 200])
        a = rng.randrange(0, 128)
        b = max(0, a + rng.choice([-64, -17, -16, -8, -1, 0, 1, 8, 16, 17, 32, 64, 200]))
        there, here = [self.make(f"getelementptr inbounds i8, ptr %m, i64 {k}") for k in (b, a)]
        self.emit(f"intrinsic llvm.memmove.p0.p0.i64(ptr {there}, ptr {here}, i64 {size}, i1 false)")

    def turns_back(self):
        """A test asked again at the end of a few blocks of which one goes back to the first."""
        rng = self.rng
        cond, most = self.truth(), rng.randint(1, 4)
        yes, no, join, next_one, last, a, b, end = [self.label() for _ in range(8)]
        self.emit(f"br i1 {cond}, label %{yes}, label %{no}")
        ways = []
        for arm in (yes, no):
            self.start(arm)
            v = self.integer(32, 1)
            ways.append((v, self.here()))
            self.jump(join)
        self.start(join)
        i, i2, v2 = self.fresh(), f"%n{self.seed}.{self.names}", f"%s{self.seed}.{self.names}"
        v = self.fresh()
        flag = self.phi("i1", [("true", ways[0][1]), ("false", ways[1][1]), (rng.choice([cond, "true", "false"]), next_one)])
        self.emit(f"{i} = phi i32 [ 0, label %{ways[0][1]} ], [ 0, label %{ways[1][1]} ], [ {i2}, label %{next_one} ]")
        self.emit(f"{v} = phi i32 [ {ways[0][0]}, label %{ways[0][1]} ], [ {ways[1][0]}, label %{ways[1][1]} ], [ {v2}, label %{next_one} ]")
        self.emit(f"{i2} = add i32 {i}, 1")
        self.emit(f"{v2} = add i32 {self.make(f'mul i32 {v}, 3')}, 1")
        self.jump(next_one)
        self.start(next_one)
        self.emit(f"br i1 {self.make(f'icmp slt i32 {i2}, {most}')}, label %{join}, label %{last}")
        self.start(last)
        self.emit(f"br i1 {rng.choice([flag, flag, cond])}, label %{a}, label %{b}")
        for arm, w in ((a, v2), (b, v)):
            self.start(arm)
            self.keep("i32", w)
            self.jump(end)
        self.start(end)

    def word_places(self):
        """Memory reached through a whole number: a checked sum with a number, read and written in other blocks than the one it is made in,
        a place, a number and an index, and compares and flags that another block branches on."""
        rng = self.rng
        base = self.make("ptrtoint ptr %m to i64")
        w = self.make(f"add i64 {base}, {self.make(f'and i64 {self.integer(64, 1)}, 63')}")
        by = rng.choice([1, 8, 16, 40, 64])
        name, start = rng.choice([("uadd", w), ("usub", self.make(f"add i64 {w}, 64"))])
        pair = self.make(f"intrinsic llvm.{name}.with.overflow.i64(i64 {start}, i64 {by})")
        at, wraps = self.make(f"extractvalue {{ i64, i1 }} {pair}, 0"), self.make(f"extractvalue {{ i64, i1 }} {pair}, 1")
        plain = self.make(f"add i64 {w}, {rng.choice([8, 24, -8 + 64])}")
        n = rng.choice([8, 32, 64])
        x, most = self.integer(n, 0), rng.choice([1, 8, 40, 100])
        kind = rng.choice(["uadd", "usub"])
        far = self.make(f"intrinsic llvm.{kind}.with.overflow.i{n}(i{n} {rng.choice([x, x, '-1', f'{most}', f'-{most}'])}, i{n} {most})")
        sum_, over = self.make(f"extractvalue {{ i{n}, i1 }} {far}, 0"), self.make(f"extractvalue {{ i{n}, i1 }} {far}, 1")
        asked = self.make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} i{n} {x}, {rng.choice(['0', '1', '-1', str(most)])}")
        one, two, end = [self.label() for _ in range(3)]
        self.emit(f"br i1 {self.truth()}, label %{one}, label %{two}")
        for arm in (one, two):
            self.start(arm)
            for _ in range(rng.randint(1, 3)):
                p = self.make(f"inttoptr i64 {rng.choice([at, at, plain])} to ptr")
                size = rng.choice(INTS)
                if rng.random() < .5:
                    self.emit(f"store i{size} {self.integer(size, 0)}, ptr {p}, align 1")
                if rng.random() < .7:
                    self.keep(f"i{size}", self.make(f"load i{size}, ptr {p}, align 1"))
            if rng.random() < .5:
                few, k = self.make(f"and i64 {self.integer(64, 1)}, 7"), rng.randint(0, 3)
                parts = [self.make(f"add i64 {w}, {rng.choice([8, 32])}"), self.make(f"shl i64 {few}, {k}") if k else few]
                if rng.random() < .3:
                    parts[1] = self.make(f"add i64 {parts[1]}, 3")
                if rng.random() < .5:
                    parts.reverse()
                p = self.make(f"inttoptr i64 {self.make(f'add i64 {parts[0]}, {parts[1]}')} to ptr")
                self.keep("i32", self.make(f"load i32, ptr {p}, align 1"))
            for flag in rng.sample([wraps, over, asked], rng.randint(1, 3)):
                yes, no, join = [self.label() for _ in range(3)]
                if rng.random() < .3:
                    flag = self.make(f"intrinsic llvm.expect.i1(i1 {flag}, i1 {rng.choice(['true', 'false'])})")
                self.emit(f"br i1 {flag}, label %{yes}, label %{no}")
                ways = []
                for side in (yes, no):
                    self.start(side)
                    ways.append((self.integer(32, 1), self.here()))
                    self.jump(join)
                self.start(join)
                self.keep("i32", self.phi("i32", ways))
            self.jump(end)
        self.start(end)
        if rng.random() < .3:
            self.keep("i64", self.make(f"sub i64 {rng.choice([at, plain])}, {base}"))
        if rng.random() < .4:
            self.keep(f"i{n}", sum_)
        if rng.random() < .2:
            self.keep("i1", rng.choice([over, asked]))

    def low_halves(self):
        """Sums, shifts and masks of 32 bits that wrap, chosen and carried round a loop, and read whole somewhere behind."""
        rng = self.rng
        values = [self.integer(32, 0), self.variable("i32"), self.make(f"add i32 {self.integer(32, 0)}, 2147483000")]

        def more(times):
            for _ in range(times):
                a, b = rng.choice(values), rng.choice(values)
                what = rng.randrange(9)
                if what < 5:
                    b = rng.choice([b, b, "255", "-256", "65535", "7", "-1", "2147483647", "0", "1", "1", "3", "8"])
                    values.append(self.make(f"{rng.choice(['add', 'sub', 'mul', 'and', 'or', 'xor', 'xor', 'add'])} i32 {a}, {b}"))
                elif what < 6:
                    values.append(self.make(f"{rng.choice(['shl', 'lshr', 'ashr'])} i32 {a}, {rng.choice([1, 3, 8, 24, 31])}"))
                elif what < 8:
                    k = rng.randrange(1, 32)
                    values.append(self.make(f"or i32 {self.make(f'shl i32 {a}, {k}')}, {self.make(f'lshr i32 {a}, {32 - k}')}"))
                else:
                    values.append(self.make(f"select i1 {self.truth()}, i32 {a}, i32 {b}"))

        more(rng.randint(3, 8))
        if rng.random() < .5:  # carried round a loop
            head, body, out = [self.label() for _ in range(3)]
            start, first = self.here(), rng.choice(values)
            self.jump(head)
            self.start(head)
            i, i2, v, v2 = [f"%{c}{self.seed}.{self.names}" for c in "jnvs"]
            self.names += 1
            self.emit(f"{i} = phi i32 [ 0, label %{start} ], [ {i2}, label %{body} ]")
            self.emit(f"{v} = phi i32 [ {first}, label %{start} ], [ {v2}, label %{body} ]")
            self.emit(f"br i1 {self.make(f'icmp slt i32 {i}, {rng.randint(1, 6)}')}, label %{body}, label %{out}")
            self.start(body)
            self.emit(f"{v2} = {rng.choice(['add', 'xor', 'mul', 'sub'])} i32 {self.make(f'shl i32 {v}, {rng.choice([1, 5, 16])}')}, {rng.choice(values)}")
            self.emit(f"{i2} = add i32 {i}, 1")
            self.jump(head)
            self.start(out)
            values.append(v)
            more(rng.randint(1, 4))
        for _ in range(rng.randint(1, 3)):
            v, how = rng.choice(values[-4:]), rng.randrange(7)
            if how < 2:
                self.keep("i64", self.make(f"{['sext', 'zext'][how]} i32 {v} to i64"))
            elif how == 2:
                self.keep("i1", self.make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} i32 {v}, {rng.choice(['0', '0', '5', rng.choice(values)])}"))
            elif how == 3:
                self.keep("i8", self.make(f"trunc i32 {self.make(f'and i32 {v}, 127') if rng.random() < .5 else v} to i8"))
            elif how == 4:
                self.keep("i32", self.make(f"{rng.choice(['udiv', 'urem', 'sdiv', 'srem'])} i32 {v}, {rng.choice([3, 8, 10])}"))
            elif how == 5:
                self.keep("i32", self.make(f"call i32 (i32, i64) @narrow32(i32 {v}, i64 {self.integer(64, 0)})"))
            else:
                self.keep("i32", v)

    def fits_behind(self):
        """A product or a sum that wraps, cut to fewer bits behind branches that say that it fits."""
        rng, n = self.rng, self.rng.choice([8, 8, 16])
        # (1 + 65536 k) (few - 65536 few k) is few in 32 bits and anything above them, which no rule knows.
        few, k = rng.choice([6, 60, 77, 99, 120]), self.integer(32, 1)
        a = self.make(f"add i32 {self.make(f'shl i32 {k}, 16')}, 1")
        b = self.make(f"sub i32 {few}, {self.make(f'mul i32 {k}, {few * 65536}')}")
        v = self.make(f"mul i32 {', '.join(rng.sample([a, b], 2))}")
        if rng.random() < .3:
            v = self.make(f"add i32 {v}, {rng.choice(['1', '-1', self.make(f'and i32 {k}, 3')])}")
        low, high, one, two, end = rng.choice([-1, 0, 5, 5]), rng.choice([100, 127, 90]), self.label(), self.label(), self.label()
        self.emit(f"br i1 {self.make(f'icmp sgt i32 {v}, {low}')}, label %{one}, label %{end}")
        self.start(one)
        self.emit(f"br i1 {self.make(f'icmp slt i32 {v}, {high}')}, label %{two}, label %{end}")
        self.start(two)
        cut = self.make(f"trunc i32 {v} to i{n}")
        self.keep("i64", self.make(f"{rng.choice(['sext', 'zext'])} i{n} {cut} to i64"))
        self.jump(end)
        self.start(end)

    def wide_words(self):
        """Products of two words added up in 128 bits, cut into words again by shifts and masks: halves that are zero, and halves nothing reads."""
        rng = self.rng

        def wide():
            v = self.make(f"{rng.choice(['zext', 'zext', 'zext', 'sext'])} i64 {self.integer(64, 0)} to i128")
            if rng.random() < .2:
                v = self.make(f"and i128 {self.value('i128', 1)}, {v}")
            return v

        total = self.make(f"mul i128 {wide()}, {wide()}")
        for _ in range(rng.randint(0, 3)):
            term = rng.choice([lambda: self.make(f"mul i128 {wide()}, {wide()}"), wide, lambda: self.value("i128", 1)])()
            total = self.make(f"{rng.choice(['add', 'add', 'add', 'sub', 'mul', 'xor'])} i128 {', '.join(rng.sample([total, term], 2))}")
        for _ in range(rng.randint(1, 3)):
            by = rng.choice([1, 51, 63, 64, 65, 127, 0, 8])
            part = self.make(f"{rng.choice(['lshr', 'ashr', 'shl'])} i128 {total}, {by}") if rng.random() < .7 else total
            if rng.random() < .75:
                n = rng.choice([64, 64, 32, 8])
                self.keep(f"i{n}", self.make(f"trunc i128 {part} to i{n}"))
            else:
                self.keep("i128", part)

    def set_up_once(self):
        """A field that is asked for, set where it is not yet, and read again where the ways meet; and one a loop writes and reads."""
        rng, n = self.rng, self.rng.choice([64, 64, 32])
        block = f"[4 x i{n}]"
        k = rng.randrange(4)
        place = self.make(f"getelementptr inbounds {block}, ptr %m, i64 0, i64 {k}")
        other = self.make(f"getelementptr inbounds {block}, ptr %m, i64 0, i64 {rng.choice([k, (k + 1) % 4])}")
        if rng.random() < .4:
            self.emit(f"store i{n} {self.integer(n, 0)}, ptr {place}, align 8")
        old = self.make(f"load i{n}, ptr {place}, align 8")
        ways = [self.label() for _ in range(rng.choice([1, 1, 2]))]
        join = self.label()
        if rng.random() < .15:
            self.emit(f"store i{n} {self.integer(n, 0)}, ptr {other}, align 8")
        self.emit(f"br i1 {self.make(f'icmp {rng.choice(ORDERS)} i{n} {old}, {self.integer(n, 0)}')}, label %{ways[0]}, label %{ways[1] if len(ways) > 1 else join}")
        for way in ways:
            self.start(way)
            if rng.random() < .8:
                self.emit(f"store i{n} {self.integer(n, 0)}, ptr {rng.choice([place, place, other])}, align 8")
            if rng.random() < .3:
                self.assign()
            self.jump(join)
        self.start(join)
        if rng.random() < .35:  # behind the ways, at a place that may be the field
            some = self.make(f"getelementptr inbounds {block}, ptr %m, i64 0, i64 {self.make(f'and i64 {self.integer(64, 1)}, 3')}")
            self.emit(f"store i{n} {self.integer(n, 0)}, ptr {rng.choice([place, other, some, some, some])}, align 8")
        if rng.random() < .15:
            place = self.make(f"getelementptr inbounds {block}, ptr %m, i64 0, i64 {k}")
        self.keep(f"i{n}", self.make(f"load i{n}, ptr {place}, align 8"))
        if rng.random() < .5:
            head, body, out, start = [self.label() for _ in range(4)]
            self.jump(start)
            self.start(start)
            if rng.random() < .5:
                self.emit(f"store i{n} {self.integer(n, 0)}, ptr {place}, align 8")
            self.jump(head)
            self.start(head)
            i, i2 = f"%j{self.seed}.{self.names}", f"%n{self.seed}.{self.names}"
            self.names += 1
            self.emit(f"{i} = phi i32 [ 0, label %{start} ], [ {i2}, label %{body} ]")
            v = self.make(f"load i{n}, ptr {place}, align 8")
            self.emit(f"br i1 {self.make(f'icmp slt i32 {i}, {rng.randint(1, 5)}')}, label %{body}, label %{out}")
            self.start(body)
            self.emit(f"store i{n} {self.make(f'add i{n} {v}, {self.integer(n, 0)}')}, ptr {rng.choice([place, place, other])}, align 8")
            self.emit(f"{i2} = add i32 {i}, 1")
            self.jump(head)
            self.start(out)
            self.keep(f"i{n}", v)

    def word_of_bytes(self):
        """A word put together a byte at a time, from another word or from memory, either way round, or nearly so."""
        rng, n = self.rng, self.rng.choice([32, 64])
        from_memory = rng.random() < .6
        if from_memory:
            count = rng.choice([4, 4, n // 8])
            base, at = "%m", rng.randrange(8)
            how = 3 if count == 4 and rng.random() < .08 else rng.randrange(3)
            if how == 3:  # an index of eight bits whose sum wraps on the way: the bytes lie at both ends of 256
                x = self.make(f"sub i8 127, {self.make(f'and i8 {self.integer(8, 1)}, 3')}")
                middle = self.make(f"getelementptr i8, ptr %m, i64 {rng.randrange(128, 700)}")
            elif how:
                x = self.make(f"mul nsw i32 {self.make(f'and i32 {self.integer(32, 1)}, 7')}, 4")
            order = list(range(count)) if rng.random() < .5 else list(range(count))[::-1]
            if rng.random() < .1:
                rng.shuffle(order)
            pieces = []
            for k, off in enumerate(order):
                if rng.random() < .04:
                    self.emit(f"store i8 {self.integer(8, 0)}, ptr {self.make(f'getelementptr i8, ptr %m, i64 {at + rng.randrange(count)}')}, align 1")
                if how == 0:
                    p = self.make(f"getelementptr i8, ptr %m, i64 {at + off}")
                elif how == 1:
                    p = self.make(f"getelementptr i8, ptr %m, i64 {self.make(f'sext i32 {self.make(f"add nsw i32 {x}, {off}") if off else x} to i64')}")
                elif how == 2:
                    p = self.make(f"getelementptr i8, ptr {self.make(f'getelementptr i8, ptr %m, i64 {self.make(f"sext i32 {x} to i64")}')}, i64 {off}")
                else:
                    p = self.make(f"getelementptr i8, ptr {middle}, i64 {self.make(f'sext i8 {self.make(f"add i8 {x}, {off}") if off else x} to i64')}")
                pieces.append((k, self.make(f"zext i8 {self.make(f'load i8, ptr {p}, align 1')} to i{n}")))
        else:
            w = rng.choice([32, 64])
            v, count = self.integer(w, 0), rng.randint(3, 8)
            around = rng.choice([count - 1, count - 1, 3, 5, 7, 8])
            pieces = []
            for k in range(min(count, n // 8)):
                byte = around - k
                if not 0 <= byte < w // 8:
                    continue
                part = self.make(f"lshr i{w} {v}, {8 * byte}") if byte else v
                if rng.random() < .8 or byte < w // 8 - 1:
                    part = self.make(f"and i{w} {part}, {rng.choice([255] * 20 + [127])}")
                if w != n:
                    part = self.make(f"{'zext' if w < n else 'trunc'} i{w} {part} to i{n}")
                pieces.append((k, part))
            if not pieces:
                return
        crooked = rng.choice([1, 4, 7]) if rng.random() < .08 else 0  # one of them does not lie on a byte of the word
        odd = rng.randrange(len(pieces))
        parts = []
        for at, (k, p) in enumerate(pieces):
            by = min(8 * k + (crooked if at == odd else 0), n - 1)
            parts.append(self.make(f"shl i{n} {p}, {by}") if by else p)
        if rng.random() < .08:  # two for one byte
            parts.append(self.make(f"shl i{n} {self.make(f'and i{n} {self.integer(n, 0)}, 255')}, {8 * rng.choice(pieces)[0]}"))
        if rng.random() < .5:
            rng.shuffle(parts)
        while len(parts) > 1:
            a = parts.pop(rng.randrange(len(parts)) if rng.random() < .3 else 0)
            b = parts.pop(0)
            parts.insert(0, self.make(f"or i{n} {a}, {b}"))
            if rng.random() < .02:
                self.keep(f"i{n}", parts[0])
        self.keep(f"i{n}", parts[0])

    def read_far(self):
        """Numbers read ahead of what is done with them, with writes to the same place between or not."""
        rng, n = self.rng, self.rng.choice([32, 64, 64])
        places = [self.make(f"getelementptr inbounds i{n}, ptr %m, i64 {rng.randrange(6)}") for _ in range(3)]
        loads = [self.make(f"load i{n}, ptr {p}, align 1") for p in places]
        values = []
        for _ in range(rng.randint(1, 4)):
            if rng.random() < .3:
                self.emit(f"store i{rng.choice([8, n])} 77, ptr {rng.choice(places)}, align 1")
            values.append(self.integer(n, 1))
        both = self.make(f"add i{n} {loads[0]}, {loads[1]}")
        total = self.make(f"add i{n} {', '.join(rng.sample([both, rng.choice(values)], 2))}")
        self.keep(f"i{n}", total)
        self.keep(f"i{n}", self.make(f"{rng.choice(['sub', 'xor', 'and', 'or'])} i{n} {', '.join(rng.sample([loads[2], rng.choice(values)], 2))}"))
        if rng.random() < .15:
            self.keep(f"i{n}", rng.choice([both, loads[0]]))

    def one_raise(self):
        """Checks that raise in one block, which is handed what it tells: of the check itself and of one before it, whose own raise tells it
        too. The blocks stand in any order."""
        rng, n = self.rng, self.rng.choice([3, 3, 4])
        x = [self.variable("i64") for _ in range(n)]
        asks, out, bad, own = [self.label() for _ in range(n)], self.label(), self.label(), self.label()
        self.jump(asks[0])
        told, first = [], f"%w{self.seed}.{self.names}"
        self.names += 1
        order = list(range(n))
        rng.shuffle(order)
        for k in order:
            self.start(asks[k])
            on = asks[k + 1] if k + 1 < n else out
            if k == 0:
                self.emit(f"{first} = mul i64 {x[0]}, 7")
                self.emit(f"br i1 {self.make(f'icmp eq i64 {x[0]}, {rng.choice([3, 77])}')}, label %{own}, label %{on}")
            else:
                v = self.make(f"add i64 {x[k]}, {k}")
                told.append((rng.choice([first, first, v]), asks[k]))
                self.emit(f"br i1 {self.make(f'icmp eq i64 {x[k]}, {rng.choice([5, 99])}')}, label %{bad}, label %{on}")
        self.start(own)
        self.raising(first)
        self.start(bad)
        self.raising(self.phi("i64", told))
        self.start(out)

    def struct_copies(self):
        """A struct read field by field and stored whole elsewhere, over itself or half over it, or nearly that."""
        rng = self.rng
        fields = [rng.choice(["i64", "i64", "i64", "double", "i32", "i16", "i8"]) for _ in range(rng.randint(2, 7))]
        if rng.random() < .7:  # without a hole between two fields
            fields = ["i64"] * rng.randint(1, 5) + rng.choice([[], ["double"], ["i32", "i32"], ["i32", "i16", "i8", "i8"]])
        kind = f"{{ {', '.join(fields)} }}"
        a = rng.randrange(0, 9) * 8
        b = rng.choice([a, a + 8, max(0, a - 8), a + 16, a + 64, rng.randrange(0, 17) * 8])
        there, here = [self.make(f"getelementptr inbounds i8, ptr %m, i64 {k}") for k in (b, a)]
        parts, order = {}, list(range(len(fields)))
        if rng.random() < .5:
            rng.shuffle(order)
        for k in order:
            of = rng.choice([k, (k + 1) % len(fields)]) if rng.random() < .05 else k
            if fields[of] != fields[k]:
                of = k
            parts[k] = self.make(f"load {fields[k]}, ptr {self.make(f'getelementptr inbounds {kind}, ptr {there if rng.random() < .02 else here}, i64 0, i32 {of}')}, align 1")
            if rng.random() < .04:
                self.emit(f"store i8 77, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {rng.choice([a, b]) + rng.randrange(16)}')}, align 1")
        whole = "zeroinitializer"
        if rng.random() < .3:
            rng.shuffle(order)
        for k in order:
            if rng.random() < .03 and fields[k] != "double":
                parts[k] = self.integer(int(fields[k][1:]), 0)
            whole = self.make(f"insertvalue {kind} {whole}, {fields[k]} {parts[k]}, {k}")
        self.emit(f"store {kind} {whole}, ptr {there}, align 1")
        if rng.random() < .15:
            k = rng.randrange(len(fields))
            self.keep(fields[k], parts[k])
        self.keep("i64", self.make(f"load i64, ptr {there}, align 1"))

    def chosen_bits(self):
        """One of two words by the bits of a third, or nearly that."""
        rng, n = self.rng, self.rng.choice([8, 32, 32, 64])
        e, f, g = [self.integer(n, 0) for _ in range(3)]
        opposite = self.make(f"xor i{n} {rng.choice([e, e, e, f])}, {rng.choice(['-1', '-1', '-1', '-2'])}")
        halves = [[e, f], [opposite, g]]
        for half in halves:
            rng.shuffle(half)
        rng.shuffle(halves)
        first, second = [self.make(f"and i{n} {a}, {b}") for a, b in halves]
        self.keep(f"i{n}", self.make(f"{rng.choice(['xor', 'or', 'add'])} i{n} {first}, {second}"))
        if rng.random() < .3:
            self.keep(f"i{n}", rng.choice([first, second, opposite]))
        a, b, c = [self.integer(n, 0) for _ in range(3)]
        for _ in range(rng.randint(0, 3)):  # what most of three words say, and again with a new one ahead of them
            pairs = [[a, b], [a, c], [b, c] if rng.random() < .85 else [b, a]]
            for pair in pairs:
                rng.shuffle(pair)
            if rng.random() < .5:
                rng.shuffle(pairs)
            x, y, z = [self.make(f"and i{n} {p}, {q}") for p, q in pairs]
            most = self.make(f"xor i{n} {', '.join(rng.sample([self.make(f'xor i{n} {x}, {y}'), z], 2))}")
            self.keep(f"i{n}", rng.choice([most, most, most, x]))
            a, b, c = self.make(f"add i{n} {most}, {self.integer(n, 0)}"), a, b

    def shared_index(self):
        """One sum of a place and a number that is the index of several addresses."""
        rng = self.rng
        by = rng.choice([1, 2, 5, -1, -3])
        if rng.random() < .6:
            x = self.make(f"and i32 {self.integer(32, 1)}, 7")
            x = self.make(f"or i32 {x}, 8")
            total = self.make(f"{rng.choice(['add', 'sub'])} nsw i32 {x}, {by}")
            index = self.make(f"sext i32 {total} to i64")
        else:
            x = self.make(f"or i64 {self.make(f'and i64 {self.integer(64, 1)}, 7')}, 8")
            total = index = self.make(f"add i64 {x}, {by}")
        for _ in range(rng.randint(2, 4)):
            n = rng.choice([8, 16, 32, 64])
            p = self.make(f"getelementptr {rng.choice(['inbounds ', ''])}i{n}, ptr %m, i64 {index}")
            if rng.random() < .4:
                self.emit(f"store i{n} {self.integer(n, 0)}, ptr {p}, align 1")
            if rng.random() < .8:
                old = self.make(f"load i{n}, ptr {p}, align 1")
                self.keep(f"i{n}", self.make(f"{rng.choice(['add', 'xor', 'sub', 'and'])} i{n} {', '.join(rng.sample([old, self.integer(n, 0)], 2))}"))
        if rng.random() < .3:
            self.keep("i64", index)

    def three_ways(self):
        """One pair of numbers compared once and again behind the first answer."""
        rng, n = self.rng, self.rng.choice([8, 16, 32, 64])
        a, b = self.integer(n, 0), rng.choice([self.integer(n, 0), "0", "7", "-1"])
        first, second = rng.choice(["eq", "ne"] + ORDERS), rng.choice(ORDERS)
        same, on, less, more, end = [self.label() for _ in range(5)]
        self.emit(f"br i1 {self.make(f'icmp {first} i{n} {a}, {b}')}, label %{same}, label %{on}")
        ways = []
        self.start(on)
        if rng.random() < .3:
            self.assign()
        pair = (b, a) if rng.random() < .2 else (a, b)
        self.emit(f"br i1 {self.make(f'icmp {second} i{n} {pair[0]}, {pair[1]}')}, label %{less}, label %{more}")
        joins = rng.random() < .2  # the first answer leads to the second question too
        for arm in (same, less, more):
            self.start(arm)
            if joins and arm == same:
                self.jump(on)
                continue
            ways.append((self.integer(32, 1), self.here()))
            self.jump(end)
        self.start(end)
        self.keep("i32", self.phi("i32", ways))

    def narrow_calls(self):
        """A call that takes and gives back a narrow number, with anything in the rest of its register."""
        rng, n = self.rng, self.rng.choice([1, 8, 16, 32])
        v = self.make(f"call i{n} (i{n}, i64) @narrow{n}(i{n} {self.truth() if n == 1 else self.integer(n, 1)}, i64 {self.integer(64, 0)})")
        if n > 1 and rng.random() < .5:
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} i{n} {v}, {rng.choice(['0', '1', self.integer(n, 0)])}"))
        if rng.random() < .6:
            self.keep("i64", self.make(f"{rng.choice(['sext', 'zext'])} i{n} {v} to i64"))
        else:
            self.keep(f"i{n}", v)

    def neutral(self):
        """A checked operation with 0 or 1, whose result and flag are read or not, and compares of what cannot be."""
        rng, n = self.rng, self.rng.choice([8, 16, 32, 64])
        name = rng.choice(["sadd", "uadd", "ssub", "usub", "smul", "umul"])
        args = [self.integer(n, 1), rng.choice(["0", "0", "1", "1", "-1", "2"])]
        if rng.random() < .4:
            args.reverse()
        pair = self.make(f"intrinsic llvm.{name}.with.overflow.i{n}(i{n} {args[0]}, i{n} {args[1]})")
        self.keep(f"i{n}", self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 0"))
        if rng.random() < .7:
            self.keep("i1", self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1"))
        x = self.make(f"{rng.choice(['zext', 'sext'])} i{n} {self.integer(n, 1)} to {'i64' if n < 64 else 'i128'}")
        self.keep("i1", self.make(f"icmp {rng.choice(ORDERS)} {'i64' if n < 64 else 'i128'} {x}, {rng.choice([0, -1, 1, (1 << n) - 1, 1 << (n - 1), (1 << (n - 1)) - 1, -(1 << (n - 1))])}"))

    def floats(self):
        """Doubles that are no numbers or have no bound, their order, twice one, and constants a loop reads."""
        rng = self.rng
        x = self.make(f"fdiv double {self.double(1)}, {self.double(1)}") if rng.random() < .6 else self.double(1)
        y = rng.choice([x, self.make(f"fdiv double {self.variable('double')}, {rng.choice(['0.0', '-0.0', '2.0'])}"), "0.0", self.double(1)])
        test = self.make(f"fcmp {rng.choice(['oeq', 'one', 'olt', 'ole', 'ogt', 'oge', 'ueq', 'une', 'ult', 'ule', 'ugt', 'uge', 'ord', 'uno'])} double {x}, {y}")
        self.keep("i1", test)
        if rng.random() < .4:
            self.keep("double", self.make(f"select i1 {test}, double {rng.choice(['1.0', '-0.0'])}, double 3.0"))
        d = self.double(1)
        self.keep("double", self.bounded(self.make(f"fmul double {rng.choice([f'{d}, 2.0', f'2.0, {d}', f'{d}, -1.0', f'{d}, 0.5'])}")))
        if rng.random() < .5 and len(self.loops) < 2:
            head, inner, end, before = self.label(), self.label(), self.label(), self.here()
            total, i = self.fresh(), self.fresh()
            start = self.make("fadd double 0.0, 1.0")
            before = self.here()
            self.jump(head)
            self.start(head)
            s2, i2 = f"%s{self.seed}.{self.names}", f"%n{self.seed}.{self.names}"
            latch = self.label()
            self.emit(f"{total} = phi double [ {start}, label %{before} ], [ {s2}, label %{latch} ]")
            self.emit(f"{i} = phi i32 [ 0, label %{before} ], [ {i2}, label %{latch} ]")
            self.emit(f"br i1 {self.make(f'icmp slt i32 {i}, {rng.randint(0, 5)}')}, label %{inner}, label %{end}")
            self.start(inner)
            if rng.random() < .4:
                self.emit("call void (ptr, i64) @poke(ptr %m, i64 3)")
            v = self.make(f"fmul double {total}, {rng.choice(['0.5', '1.25'])}")
            self.jump(latch)
            self.start(latch)
            self.emit(f"{s2} = fadd double {v}, {rng.choice(['0.5', '-3.0', d])}")
            self.emit(f"{i2} = add nsw i32 {i}, 1")
            self.jump(head)
            self.start(end)
            self.keep("double", self.bounded(total))

    def raising(self, *made):
        """A block that ends the function by a call that does not come back, with a number made of what the loop made, or of nothing of it."""
        rng = self.rng
        v = rng.choice([self.integer(64, 0), *made])
        if rng.random() < .4:
            v = self.make(f"add i64 {v}, {rng.randint(1, 9)}")
        self.emit(f"call void (i64) @fail(i64 {v})")
        self.emit("unreachable")

    def list_loop(self):
        """A walk of a list by its size and its buffer, which the loop may write or a call may change, with what else a loop's body asks:
        whether the list is there, a flag of outside, a way out of its own. What the head makes is read behind every way out."""
        rng = self.rng
        there = "@list"
        if rng.random() < .3:
            there = self.make(f"select i1 {self.truth()}, ptr @list, ptr null")

        def field(k):
            return self.make(f'getelementptr inbounds %"Array(Int32)", ptr {there}, i32 0, i32 {k}')
        if rng.random() < .5:
            self.emit(f"call void (ptr, i64) @refill(ptr @list, i64 {self.integer(64, 1)})")
        by_size = there == "@list" and rng.random() < .7
        many = self.make(f"and i32 {self.integer(32, 1)}, 7")
        asked = self.truth()
        before = self.here()
        head, inner, latch, leave, last = [self.label() for _ in range(5)]
        self.jump(head)
        self.start(head)
        i, total = self.fresh(), self.fresh()
        i2, t2 = f"%n{self.seed}.{self.names}", f"%s{self.seed}.{self.names}"
        begin = rng.choice([0, 0, 0, 1, 9])
        self.emit(f"{i} = phi i32 [ {begin}, label %{before} ], [ {i2}, label %{latch} ]")
        self.emit(f"{total} = phi i32 [ 0, label %{before} ], [ {t2}, label %{latch} ]")
        made = [i, total]
        if rng.random() < .4:
            made.append(self.make(f"mul i32 {total}, {rng.choice(['7', many])}"))
        if rng.random() < .15:
            self.emit(f"call void (ptr, i64) @refill(ptr @list, i64 {self.integer(64, 0)})")
        size = self.make(f"load i32, ptr {field(0)}, align 4") if by_size else many
        if rng.random() < .1:
            self.assign()
        self.emit(f"""br i1 {self.make(f"icmp {rng.choice(['slt', 'slt', 'ult', 'ne'] if begin == 0 else ['slt'])} i32 {i}, {size}")}, label %{inner}, label %{leave}""")
        self.start(inner)
        wide = self.make(f"sext i32 {i} to i64")
        sum64 = self.make(f"sext i32 {total} to i64")
        if rng.random() < .3:  # a check of what no turn changes
            bad, on = self.label(), self.label()
            self.emit(f"br i1 {asked}, label %{on}, label %{bad}")
            self.start(bad)
            self.raising(wide, sum64)
            self.start(on)
        if there != "@list":
            bad, on = self.label(), self.label()
            self.emit(f"br i1 {self.make(f'icmp eq ptr {there}, null')}, label %{bad}, label %{on}")
            self.start(bad)
            self.raising(wide, sum64)
            self.start(on)
        def leave_early():
            quit, on = self.label(), self.label()
            self.emit(f"br i1 {rng.choice([self.truth(), self.make(f'icmp eq i32 {i}, {rng.randint(0, 5)}')])}, label %{quit}, label %{on}")
            self.start(quit)
            if rng.random() < .3:
                self.emit(f"ret i64 {self.make(f'sext i32 {total} to i64')}")
            else:
                self.jump(last)
            self.start(on)
        early = rng.choice([1, 2, 2, 0, 0, 0])  # a way out of its own before the element is read, or behind it
        if early == 1:
            leave_early()
        count = self.make(f"load i32, ptr {field(0)}, align 4")
        fits, out = self.label(), self.label()
        self.emit(f"br i1 {self.make(f'icmp ult i32 {i}, {count}')}, label %{fits}, label %{out}")
        self.start(out)
        self.raising(wide, sum64)
        self.start(fits)
        buffer = self.make(f"load ptr, ptr {field(2)}, align 8")
        at = self.make(f"getelementptr inbounds i32, ptr {buffer}, i64 {wide}")
        v = self.make(f"load i32, ptr {at}, align 4")
        if early == 2:
            leave_early()
        roll = rng.random()
        if roll < .35:
            self.emit(f"store i32 {self.make(f'add i32 {v}, {rng.randint(1, 9)}')}, ptr {at}, align 4")
        elif roll < .45:
            self.emit(f"call void (ptr, i64) @refill(ptr @list, i64 {wide})")
        elif roll < .55:
            self.emit(f"store i32 {self.make(f'sub i32 {count}, 1')}, ptr {field(0)}, align 4")
        self.jump(latch)
        self.start(latch)
        self.emit(f"{t2} = add i32 {self.make(f'mul i32 {total}, 3')}, {v}")
        self.emit(f"{i2} = add nsw i32 {i}, 1")
        self.jump(head)
        self.start(leave)
        if rng.random() < .3:
            self.keep("i32", self.phi("i32", [(rng.choice(made), head)]))
        if rng.random() < .3:
            self.assign()
        self.jump(last)
        self.start(last)
        for v in made:
            if rng.random() < .7:
                self.keep("i32", v)

    def word_loop(self):
        """The library's memcpy, of this module's own: some words a turn, all loaded and then stored."""
        rng = self.rng
        n = rng.choice([32, 32, 64, 96])
        a = rng.randrange(0, 240 - n)
        b = rng.choice([a + 256, a + 256 + rng.randrange(0, 8), a - n if a >= n else a + n])  # never one over the other
        self.emit(f"call void (ptr, ptr, i64) @memcpy(ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {b}')}, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {a}')}, i64 {n})")

    def runs(self):
        """Words loaded in a row and stored in a row, in order or not, whose places may meet; and copies of an odd length."""
        rng, count = self.rng, self.rng.randint(2, 6)
        a = rng.randrange(0, 40) * 8
        b = rng.choice([a + 8 * rng.randint(-3, 3), rng.randrange(0, 40) * 8])
        b = max(0, b)
        order = list(range(count))
        if rng.random() < .2:
            rng.shuffle(order)
        self.here()
        loads = [(k, self.make(f"load i64, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {a + 8 * k}')}, align {rng.choice([1, 8])}")) for k in order]
        if rng.random() < .15:
            self.emit(f"store i64 {self.integer(64, 0)}, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {a}')}, align 1")
        for n, (k, v) in enumerate(loads):
            k = k if rng.random() < .95 else rng.randrange(count)
            self.emit(f"store i64 {v}, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {b + 8 * k}')}, align 1")
        self.here()
        if rng.random() < .3:
            self.keep("i64", rng.choice(loads)[1])

    def updates(self):
        """A place of the block or a variable read, changed and written back, with its old value, its new one or a flag read behind."""
        rng, n = self.rng, self.rng.choice([8, 16, 32, 64, 128])
        at = self.address(n) if n < 128 else self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 60) * 8}")
        old = self.make(f"load i{n}, ptr {at}, align 1")
        by = self.value(f"i{n}")
        if rng.random() < .25:
            self.emit(f"store i{n} {self.value(f'i{n}')}, ptr {at if rng.random() < .5 else self.address(n) if n < 128 else at}, align 1")
        ops = ["add", "sub", "xor", "or", "and"]
        if n < 128 and rng.random() < .3:
            pair = self.make(f"intrinsic llvm.{rng.choice(['sadd', 'uadd', 'ssub', 'usub'])}.with.overflow.i{n}(i{n} {old}, i{n} {by})")
            v = self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 0")
            self.emit(f"store i{n} {v}, ptr {at}, align 1")
            self.keep("i1", self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1"))
        else:
            op = rng.choice(ops)
            if op == "and" and rng.random() < .6:  # a mask that a shorter operation makes too
                by = rng.choice(["1", "255", "65535", "2147483647", "-256", *(["4294967040", "2147483648", "4294901760"] if n == 64 else [])] if n > 16 else ["1", "15", "-8"])
            v = self.make(f"{op} i{n} " + ", ".join([old, by] if rng.random() < .7 else [by, old]))
            self.emit(f"store i{n} {v}, ptr {at}, align 1")
        roll = rng.random()
        if roll < .3:
            self.keep("i1", self.make(f"icmp {rng.choice(['eq', 'ne', 'slt', 'sgt', 'ult', 'uge'])} i{n} {v}, 0"))
        elif roll < .5:
            self.keep(f"i{n}", rng.choice([old, v]))
        if rng.random() < .5 and n < 128:  # a compare with memory, on either side, and with a number
            m = self.make(f"load i{n}, ptr {self.address(n)}, align 1")
            pair = [m, rng.choice([self.integer(n, 0), "0", "1", self.constant(f"i{n}")])]
            if rng.random() < .4:
                pair.reverse()
            self.keep("i1", self.make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} i{n} {pair[0]}, {pair[1]}"))
            if rng.random() < .2:
                self.keep(f"i{n}", m)

    def wide_updates(self):
        """A narrow place read, changed as a wider number and written back, narrow again or wide over its neighbours; or a wide one
        of which the low half is changed and the rest cleared."""
        rng, n = self.rng, self.rng.choice([8, 16, 32])
        if rng.random() < .4:
            at = self.address(64)
            low = self.make(f"trunc i64 {self.make(f'load i64, ptr {at}, align 1')} to i32")
            low = self.make(f"{rng.choice(['add', 'sub', 'xor', 'or', 'and'])} i32 {low}, {rng.choice(['1', '-1', '4096', self.integer(32, 0)])}")
            self.emit(f"store i64 {self.make(f'zext i32 {low} to i64')}, ptr {at}, align 1")
            return
        w = rng.choice([w for w in (16, 32, 64) if w > n])
        at = self.address(w)
        v = self.make(f"{rng.choice(['zext', 'sext'])} i{n} {self.make(f'load i{n}, ptr {at}, align 1')} to i{w}")
        v = self.make(f"{rng.choice(['add', 'sub', 'xor', 'or', 'and'])} i{w} {v}, {rng.choice(['1', '-1', self.integer(w, 0)])}")
        if rng.random() < .5:
            self.emit(f"store i{w} {v}, ptr {at}, align 1")
        else:
            self.emit(f"store i{n} {self.make(f'trunc i{w} {v} to i{n}')}, ptr {at}, align 1")

    def casts(self):
        """A number made an address and back, whole or by way of a narrower one that drops its upper half."""
        rng, v = self.rng, self.integer(64, 1)
        p = self.make(f"inttoptr i64 {v} to ptr")
        n = rng.choice([64, 32, 32, 16])
        w = self.make(f"ptrtoint ptr {p} to i{n}")
        if rng.random() < .7:
            w = self.make(f"ptrtoint ptr {self.make(f'inttoptr i{n} {w} to ptr')} to i64")
            n = 64
        self.keep(f"i{n}", w)

    def address_kept(self):
        """An address written into the place it names, compared with itself read back, and then something else there."""
        rng, limit = self.rng, code.BLOCK // 16 - 1
        index = self.make(f"and i64 {self.integer(64, 0)}, {limit}")
        far = rng.randint(1, limit)
        where = lambda: self.make(f"getelementptr inbounds i64, ptr {self.make(f'getelementptr inbounds i64, ptr %m, i64 {index}')}, i64 {far}")
        after = self.integer(64, 0)  # read before the address lies there: where the block lies is the linker's
        at = where()
        self.emit(f"store ptr {at}, ptr {at}, align 1")
        again = where()
        same = self.make(f"icmp {rng.choice(['eq', 'ne'])} ptr {self.make(f'load ptr, ptr {again}, align 1')}, {again}")
        self.emit(f"store i64 {after}, ptr {again}, align 1")
        self.keep("i1", same)

    def carried(self):
        """Truth values added to a number, a compare's and a sum's, one or two of them."""
        rng, n = self.rng, self.rng.choice([32, 64])
        v = self.integer(n, 1)
        for _ in range(rng.randint(1, 3)):
            t = self.truth()
            if rng.random() < .6:
                w = rng.choice([32, 64])
                t = self.make(f"icmp {rng.choice(['ult', 'ugt', 'uge', 'ule'])} i{w} {self.integer(w, 0)}, {rng.choice([self.integer(w, 0), '1', '7'])}")
            wide = self.make(f"zext i1 {t} to i{n}")
            v = self.make(f"{rng.choice(['add', 'add', 'sub'])} i{n} " + ", ".join([v, wide] if rng.random() < .7 else [wide, v]))
            if rng.random() < .2:
                self.keep(f"i{n}", wide)
            if rng.random() < .3:
                u = self.make(f"icmp {rng.choice(['ult', 'uge'])} i64 {self.integer(64, 0)}, {self.integer(64, 0)}")
                one = self.make(f"zext i1 {u} to i{n}")
                v = self.make(f"add i{n} {v}, {self.make(f'add i{n} {one}, {one}')}")
        self.keep(f"i{n}", v)

    def allocate(self):
        """An object of the runtime's, with fields of every width, that is given away or not, and asked for with flags known or not."""
        rng, size = self.rng, self.rng.choice([16, 24, 32, 64, 80])
        flags = rng.choice(["0", "0", "0", "1", self.make(f"zext i1 {self.truth()} to i64")])
        asked = size if rng.random() < .6 else self.make(f"or i64 {self.make(f'and i64 {self.integer(64, 0)}, 16')}, {size}")
        new = lambda: self.make(f"call ptr (i64, i64, i64) @__iyi_new(i64 {asked}, i64 {rng.randint(1, 90)}, i64 {flags})")
        if rng.random() < .3:  # one of two, made on two ways
            yes, no, end = self.label(), self.label(), self.label()
            self.emit(f"br i1 {self.truth()}, label %{yes}, label %{no}")
            self.start(yes)
            one = new()
            self.jump(end)
            self.start(no)
            two = new()
            self.jump(end)
            self.start(end)
            p = self.phi("ptr", [(one, yes), (two, no)])
        else:
            p = new()
        for k in range(0, size, 8):
            if flags != "0" or rng.random() < .4:
                self.emit(f"store i64 {self.integer(64, 0)}, ptr {self.make(f'getelementptr inbounds i8, ptr {p}, i64 {k}')}, align 8")
        given = rng.random() < .5

        def give():
            self.emit(f"call void (ptr, i64, ptr) @kept(ptr {p}, i64 {size}, ptr %m)")
        if given and rng.random() < .5:
            give()
        for _ in range(rng.randint(1, 3)):
            kind = rng.choice(KINDS + ["double"])
            n = code.bits(kind) // 8
            at = self.make(f"getelementptr inbounds i8, ptr {p}, i64 {rng.randrange(size // n) * n}")
            if rng.random() < .5:
                self.emit(f"store {kind} {self.value(kind)}, ptr {at}, align {min(n, 8)}")
            else:
                self.keep(kind if kind != "double" else "i64", self.make(f"load {kind if kind != 'double' else 'i64'}, ptr {at}, align {min(n, 8)}"))
            if rng.random() < .3:
                self.assign()
        if given:
            give()

    def flag_loop(self):
        """A loop whose own head asks a flag that is known on the way in."""
        rng, kind = self.rng, self.rng.choice(["i1", "i8", "i32", "i64", "i128"])
        before = self.here()
        head, inner, end = self.label(), self.label(), self.label()
        t, i, v = self.fresh(), self.fresh(), self.fresh()
        i2, t2, v2 = [f"%{x}{self.seed}.{self.names}" for x in "nts"]
        latch = self.label()
        self.jump(head)
        self.start(head)
        self.emit(f"{i} = phi i32 [ 0, label %{before} ], [ {i2}, label %{latch} ]")
        self.emit(f"{v} = phi i64 [ 7, label %{before} ], [ {v2}, label %{latch} ]")
        self.emit(f"{t} = phi {kind} [ {'true' if kind == 'i1' else rng.choice(['1', '0', '85'])}, label %{before} ], [ {t2}, label %{latch} ]")
        self.emit(f"""br i1 {self.make(f"icmp ne {kind} {t}, {'false' if kind == 'i1' else '0'}")}, label %{inner}, label %{end}""")
        self.start(inner)
        made = self.make(f"add i64 {self.make(f'mul i64 {v}, 5')}, {self.integer(64, 0)}")
        if rng.random() < .3:
            self.assign()
        self.jump(latch)
        self.start(latch)
        self.emit(f"{v2} = add i64 {made}, 1")
        self.emit(f"{i2} = add i32 {i}, 1")
        test = self.make(f"icmp slt i32 {i2}, {rng.randint(1, 5)}")
        self.emit(f"{t2} = {f'and i1 {test}, true' if kind == 'i1' else f'zext i1 {test} to {kind}'}")
        self.jump(head)
        self.start(end)
        self.keep("i64", v)
        self.keep("i32", i)

    def own_calls(self):
        """The function's own functions, each called with one constant everywhere, or with two."""
        rng = self.rng
        for name, params, fixed, gives in self.own:
            for _ in range(rng.randint(1, 3)):
                given = []
                for (kind, _), one in zip(params, fixed):
                    if one is not None and rng.random() < .97:
                        v = one
                    elif kind == "ptr":
                        v = rng.choice(["@one", "@two", "%m"])
                    elif kind in ("i1", "double"):
                        v = self.value(kind)
                    else:
                        v = rng.choice([self.constant(kind), self.value(kind)])
                    given.append(f"{kind} {v}")
                v = self.make(f"call {gives} ({', '.join(kind for kind, _ in params)}) @{name}({', '.join(given)})")
                self.keep(gives, v)
                if rng.random() < .3:
                    self.assign()
        if self.copier:  # it writes to its own copy of the global
            for _ in range(rng.randint(1, 2)):
                self.keep("i64", self.make(f"call i64 (ptr, i64) @c{self.seed}(byval(%P) ptr @area, i64 {self.value('i64')})"))
            self.keep("i64", self.make("load i64, ptr getelementptr (%P, ptr @area, i32 0, i32 1), align 8"))

    def build(self):
        rng = self.rng
        self.budget += 9
        self.widened = set()
        self.own, self.copier = [], rng.random() < .1
        for k in range(rng.choice([0, 1, 1, 2])):
            params = [(rng.choice(["i1", "i8", "i16", "i32", "i64", "i128", "i128", "double", "ptr"]), f"%p{j}") for j in range(rng.randint(1, 4))]
            fixed = []
            for kind, _ in params:
                one = {"i1": rng.choice(["true", "false"]), "double": rng.choice(["1.5", "-0.0"]), "ptr": rng.choice(["@one", "@two"])}.get(kind)
                fixed.append((one or self.constant(kind)) if rng.random() < .75 else None)
            self.own.append((f"o{self.seed}_{k}", params, fixed, rng.choice(["i64", "i64", "i64", "i1", "i8", "i16", "i32", "i128"])))
        super().build()

    def statement(self, depth):
        rng = self.rng
        if depth > 2 or rng.random() < .25:
            super().statement(depth)
            return
        if depth == 0 and self.seed % 16 == 7 and not self.nested:
            self.nested = True
            self.nest()
            return
        self.budget -= 3
        rng.choice([self.choices, self.choices, self.compare_choice, self.wraps, self.ranges, self.tags, self.tags, self.again, self.again, self.words,
                    self.words, self.slot_phis, self.structs, self.narrow, self.narrow, self.neutral, self.floats, self.list_loop, self.list_loop, self.runs,
                    self.updates, self.updates, self.wide_updates, self.casts, self.address_kept, self.carried, self.allocate, self.allocate, self.flag_loop, self.word_loop, self.wraps, self.twins, self.recurring, self.recurring,
                    self.own_halves, self.narrow_calls, self.addresses, self.word_places, self.word_places, self.three_ways, self.low_halves, self.low_halves, self.low_halves, self.chosen_bits, self.struct_copies, self.struct_copies, self.one_raise, self.read_far, self.read_far, self.word_of_bytes, self.word_of_bytes, self.wide_words, self.wide_words, self.set_up_once, self.set_up_once, self.shared_index, self.shared_index, self.fits_behind, self.widened_loads, self.moves, self.turns_back,
                    self.clamps, self.clamps, *([self.dispatch, self.dispatch, self.spans] if type(self) is RuleFunction else []), self.bump, self.type_ends, self.widened_pair, self.element_loop])()

    def finish(self):
        self.own_calls()

    def text(self):
        text = super().text()
        if self.copier:
            text += COPIER.replace("NAME", f"c{self.seed}")
        return text + "".join(self.helper_text(name, params, kind) for name, params, _, kind in self.own)

    def helper_text(self, name, params, result):
        """What a function of its own does with its parameters: every bit of each counts, some decide a way."""
        rng, lines, n = self.rng, [], 0

        def make(text):
            nonlocal n
            n += 1
            lines.append(f"  %w{n} = {text}")
            return f"%w{n}"

        def answer(v):
            if result == "i128":
                v = make(f"mul i128 {make(f'sext i64 {v} to i128')}, 1000000000000000003")
            elif result != "i64":
                v = make(f"trunc i64 {v} to {result}")
            lines.append(f"  ret {result} {v}")
        total = "17"
        for kind, p in params:
            if kind == "i1":
                v = make(f"select i1 {p}, i64 3, i64 {rng.choice([0, 5])}")
            elif kind == "double":
                v = make(f"bitcast double {make(f'fadd double {p}, 1.0')} to i64")
            elif kind == "ptr":
                v = make(f"load i64, ptr {p}, align 1")
            elif kind == "i128":
                low = make(f"trunc i128 {p} to i64")
                high = make(f"trunc i128 {make(f'lshr i128 {p}, 64')} to i64")
                v = make(f"xor i64 {low}, {make(f'mul i64 {high}, 7')}")
            elif kind == "i64":
                v = p
            else:
                v = make(f"{rng.choice(['sext', 'zext'])} {kind} {p} to i64")
            total = make(f"add i64 {make(f'mul i64 {total}, 31')}, {v}")
        numbers = [(kind, p) for kind, p in params if kind in KINDS]
        if numbers and rng.random() < .6:
            kind, p = rng.choice(numbers)
            test = make(f"icmp {rng.choice(ORDERS + ['eq', 'ne'])} {kind} {p}, {self.constant(kind)}")
            lines += [f"  br i1 {test}, label %yes, label %no", "yes:"]
            answer(make(f"xor i64 {total}, 85"))
            lines.append("no:")
        answer(total)
        how = " noinline" if rng.random() < .5 else ""
        return f"define internal {result} @{name}({', '.join(f'{kind} {p}' for kind, p in params)}){how} {{\nentry:\n" + "\n".join(lines) + "\n}\n"


COPIER = """define internal i64 @NAME(byval(%P) ptr %p, i64 %x) noinline {
entry:
  %q = getelementptr inbounds %P, ptr %p, i32 0, i32 1
  %old = load i64, ptr %q, align 8
  store i64 %x, ptr %q, align 8
  %new = load i64, ptr %q, align 8
  %r = sub i64 %old, %new
  ret i64 %r
}
"""


def module(first, last, maker=RuleFunction, header=HEADER):
    leaves, parts = [], []
    for seed in range(first, last):
        made = maker(seed, leaves[-6:])
        if not made.calls:
            leaves.append(seed)
        parts.append(made.text())
    entry = ENTRY.replace("HEADED", HEADED if first // 50 % 4 != 2 else "").replace("TAKEN", TAKEN_APART if first // 50 % 8 == 2 else TAKEN).replace("ONCE", ONCE if first // 50 % 4 == 1 else "").replace("TWICE", TWICE if first // 50 % 4 == 3 else "")
    if maker is RuleFunction and first // 50 % 8 == 4:
        entry = ENTRY.replace("HEADED", HALF).replace("ONCE", "").replace("TWICE", "").replace("declare external ptr @take", "declare external i64 @take")
        entry = entry.replace("TAKEN", TAKEN.replace("%at = call ptr", "%number = call i64") + "  %at = inttoptr i64 %number to ptr\n")
    return header + entry + copy_text(first // 50) + "\n".join(parts)


def for_target(text, target):
    return code.for_target(text, target)


# wasm has no longjmp: the host ends the function (bench/lib/native_flow_wasm.mjs).
JUMPS = """#ifdef __wasm__
typedef int jmp_buf[1];
void host_throw(void) __attribute__((import_module("host"), import_name("throw"), noreturn));
#define setjmp(back) 0
#define longjmp(back, value) host_throw()
#else
#include <setjmp.h>
#endif
"""


def sources():
    """The C files: the list is filled anew at every run of a function, and by the functions themselves."""
    made = code.sources()
    made["helpers"] = made["helpers"].replace("void ABI poke(", """static int32_t elements[8];
struct { int32_t size, room; int32_t *at; } list = { 0, 8, elements };
void ABI refill(void *which, int64_t n) { (void)which; list.size = (int32_t)((uint64_t)n % 7); for (int k = 0; k < 8; k++) elements[k] = (int32_t)(n * (k + 3)); LEVEL; SPOIL; }
void ABI poke(""", 1)
    made["helpers"] = made["helpers"].replace("void ABI poke(", """static uint64_t arena[1 << 16], used;
/* A narrow number's register holds anything above it, both ways. */
#define NARROW(n) uint64_t ABI narrow##n(uint64_t v, uint64_t by) { v = (v & (((uint64_t)1 << n) - 1)) * 0x9e3779b97f4a7c15u + by; LEVEL; SPOIL; return v; }
#ifdef __wasm__ /* there it is an i32 */
#undef NARROW
#define NARROW(n) uint32_t narrow##n(uint32_t v, uint64_t by) { return (uint32_t)((v & (((uint64_t)1 << n) - 1)) * 0x9e3779b97f4a7c15u + by); }
#endif
NARROW(1) NARROW(8) NARROW(16) NARROW(32)
void ABI fail(int64_t code) { failed = (uint64_t)code * 977 + 1; longjmp(back, 1); }
/* An i1 is one bit of its register, and the rest of it anything. */
void *ABI take(int64_t size, uint8_t clear, int64_t bits, int64_t type) {
  uint64_t *at = arena + used + 2; if (used > (1 << 16) - 64) used = 0; else used += (uint64_t)size / 8 + 2;
  at[-1] = 0; at[-2] = (uint64_t)bits * 1000 + (uint64_t)type; memset(at, clear & 1 ? 0 : 0xab, (size_t)size); LEVEL; SPOIL; return at; }
void ABI kept(uint64_t *at, int64_t size, uint64_t *into) { uint64_t h = at[-1] * 31 + at[-2]; for (int k = 0; k < size / 8; k++) h = h * 31 + at[k]; into[(uint64_t)h % 8] += h; LEVEL; SPOIL; }
void ABI poke(""", 1)
    made = {name: text.replace("#include <string.h>\n", "#include <string.h>\n" + JUMPS + "extern jmp_buf back; extern uint64_t failed;\n", 1) for name, text in made.items()}
    made["main"] = made["main"].replace("int main(int argc", "jmp_buf back; uint64_t failed;\n#ifdef __wasm__\n__attribute__((export_name(\"failed_value\"))) uint64_t failed_value(void) { return failed; }\n#endif\nvoid ABI refill(void *which, int64_t n);\nint main(int argc", 1).replace("      uint64_t r = RUN(", "      refill(0, (int64_t)(x >> 5));\n      uint64_t r = setjmp(back) ? failed : RUN(", 1)
    return made
