#!/usr/bin/env python3
"""native_loop_flow.py: the functions that native_code_flow.py --kind loop checks.

Walks over arrays as the front end writes them: the size and the buffer read from the array's header, the index compared with the
size as an unsigned number, the way behind a failed compare that takes an index from the end or raises, sums that raise. Around that
everything a rule over such a loop has to ask about is varied: where the counter starts and by how much it goes, up or down, against
what it is tested and how, what the index is made of (the counter and numbers, one of them near the end of its type, taken from
either side, twice the counter, another counter), how many arrays there are and whether two of them share a buffer in part, whether
the loop is left early, writes a header, calls, sums with or without a check, and what is read behind it. Beside those walks stand
loops that do the same to every element with no check at all, over buffers that meet or do not.

The arrays lie in the C program, which fills them anew before every run and counts what is in them after it: a raise at another turn,
or behind another store, shows.
"""
import native_rule_flow as rule

ELEMENTS = {"i8": ("Int8", 1), "i16": ("Int16", 2), "i32": ("Int32", 4), "i64": ("Int64", 8), "double": ("Float64", 8), "float": ("Float32", 4)}
MANY = 3  # arrays of each element
HEADER = rule.HEADER.replace('%"Array(Int32)" = type { i32, i32, ptr }\n', "") + "".join(f'%"Array({name})" = type {{ i32, i32, ptr }}\n' for name, _ in ELEMENTS.values()) \
    + "".join(f"@{kind}_{k} = external global i8\n" for kind in ELEMENTS for k in range(MANY)) + "declare external void @deal(i64)\n"
OUTSIDE = rule.OUTSIDE + [(f"{kind}_{k}", 1) for kind in ELEMENTS for k in range(MANY)] + [("deal", 0)]
FLIP = {"slt": "sge", "sle": "sgt", "sgt": "sle", "sge": "slt", "ult": "uge", "ule": "ugt", "ne": "eq", "eq": "ne"}


class LoopFunction(rule.RuleFunction):
    def field(self, array, k):
        return self.make(f'getelementptr inbounds %"Array({ELEMENTS[array.rsplit("_", 1)[0][1:]][0]})", ptr {array}, i32 0, i32 {k}')

    def expect(self, cond):
        return self.make(f"intrinsic llvm.expect.i1(i1 {cond}, i1 false)") if self.rng.random() < .7 else cond

    def way(self, cond, yes, no):
        """A branch on a compare or on its opposite."""
        self.emit(f"br i1 {cond}, label %{yes}, label %{no}")

    def stop(self, made):
        """The ways that raise: each its own block, written behind the loop."""
        bad = self.label()
        self.bad.append((bad, list(made)))
        return bad

    def checked_sum(self, n, name, a, b, made):
        pair = self.make(f"intrinsic llvm.{name}.with.overflow.i{n}(i{n} {a}, i{n} {b})")
        v, over = self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 0"), self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1")
        on = self.label()
        self.way(self.expect(over), self.stop(made), on)
        self.start(on)
        return v

    def total(self, op, a, b, made):
        """a + b or a - b of 32 bits: checked, or not, or said not to wrap where it cannot."""
        if self.rng.random() < .75:
            return self.checked_sum(32, "sadd" if op == "add" else "ssub", a, b, made)
        return self.make(f"{op} i32 {a}, {b}")

    def index(self, loop):
        """An index of 32 bits: the counter, and what a program makes of one."""
        rng, i = self.rng, loop["i"]
        if rng.random() < .12 and not loop.get("within"):  # what an element says, or a part of a number, kept below some number
            loop["within"] = True
            v = self.read(loop, rng.choice(["i8", "i32"]))[0] if rng.random() < .6 else self.make(f"trunc i32 {self.make(f'mul i32 {i}, 7')} to i8")
            loop["within"] = False
            return self.little(v)
        roll = rng.random()
        if roll < .45:
            return i
        if roll < .6:
            return self.total(rng.choice(["add", "add", "sub"]), i, rng.choice(["1", "1", "2", "3", "-1", "7"]), loop["made"])
        if roll < .72:
            return self.total("sub", rng.choice([loop["near"], loop["near"], "9", "31"]), i, loop["made"])
        if roll < .84:
            return self.total("add", *rng.sample([i, loop["small"]], 2), loop["made"])
        if roll < .9:
            v = self.make(f"shl nsw i32 {i}, 1") if rng.random() < .3 and loop["tame"] else self.checked_sum(32, "smul", i, rng.choice(["2", "2", "4", "3"]), loop["made"])
            return v if rng.random() < .5 else self.total("add", v, "1", loop["made"])
        if roll < .96 and loop["other"]:
            return loop["other"]
        return self.total("add", loop["back"], i, loop["made"]) if roll < .99 else self.make(f"and i32 {i}, 7")

    def little(self, v):
        """A number of 32 bits that is one of a few, by what makes it, of one of 8 or 32."""
        rng = self.rng
        narrow = any(line.startswith(f"  {v} = ") and (" i8" in line.split("=", 1)[1][:12] or line.endswith("to i8")) for line in self.lines)
        wide = self.make(f"{rng.choice(['zext', 'zext', 'sext'])} i8 {v} to i32") if narrow else v
        roll = rng.random()
        if roll < .2 and narrow:
            return wide
        if roll < .6:
            return self.make(f"and i32 {wide}, {rng.choice([3, 7, 15, 31, 12, -4, -8])}")
        if roll < .75:
            return self.make(f"lshr i32 {wide}, {rng.choice([27, 28, 30, 4])}")
        if roll < .9:
            return self.make(f"{rng.choice(['urem', 'srem'])} i32 {wide}, {rng.choice([5, 8, 21])}")
        return self.make(f"select i1 {self.make(f'icmp slt i32 {wide}, 9')}, i32 {self.make(f'and i32 {wide}, 7')}, i32 {rng.randrange(12)}")

    def element(self, loop, kind=None, this=None, ends=None, act=None):
        """The address of an element behind its check, and the element's type."""
        rng = self.rng
        kind = kind or rng.choice(loop["kinds"])
        array = f"@{kind}_{rng.randrange(MANY)}"
        # An element of a few before is asked for again, or its index in another array: what its checks said is known on some ways alone.
        before = [one for one in loop.get("before", []) if one[0] == kind]
        if this:
            array, index = this
        elif before and rng.random() < .3:
            index = rng.choice(before)
            array, index = index[1] if rng.random() < .7 else array, index[2]
        else:
            index = self.index(loop)
            if not loop.get("within"):
                loop["before"] = loop.get("before", [])[-3:] + [(kind, array, index)]
        known = loop["sizes"].get(array)
        size = known if known and rng.random() < .5 else self.make(f"load i32, ptr {self.field(array, 0)}, align 4")
        fits, out = self.label(), self.label()
        told = loop["made"] + [size] if rng.random() < .5 else loop["made"]  # what a raise tells about
        if rng.random() < .04:  # the size is another by the time it is told
            less = rng.choice([self.make(f"and i32 {loop['small']}, 31"), "3"])  # and never below zero: all of memory would be below that
            self.emit(f"store i32 {less}, ptr {self.field(array, 0)}, align 4")
        roll = rng.random()
        direct = roll < .75 and rng.random() < .15
        if direct:  # the check goes to the raise of several without a block of its own
            if not loop.get("shared"):
                loop["shared"] = (self.label(), [])
            way = self.here()
            earlier = [one for _, _, one in loop.get("before", [])[:-1]] or [size]
            loop["shared"][1].append((self.make(f"add i32 {index}, {rng.randint(1, 9)}"), rng.choice([size, *loop["sizes"].values(), *earlier]), way))
            out = loop["shared"][0]
        if roll < .75:
            wide, count = self.make(f"sext i32 {index} to i64"), self.make(f"sext i32 {size} to i64")
            self.way(self.make(f"icmp ult i64 {wide}, {count}") if rng.random() < .85 else self.make(f"icmp ugt i64 {count}, {wide}"), fits, out)
        elif roll < .9:
            self.way(self.make(f"icmp ult i32 {index}, {size}"), fits, out)
            wide = None
        elif roll > .96:  # without its sign, first against what no rule knows
            more, wide = self.label(), self.make(f"zext i32 {index} to i64")
            i = loop["i"]
            square = self.make(f"mul i32 {i}, {i}")
            some = self.make(f"zext i32 {self.make(f'and i32 {square}, 63')} to i64")
            self.way(self.make(f"icmp slt i64 {wide}, {self.make(f'or i64 {some}, 4096')}"), more, out)
            self.start(more)
            self.way(self.make(f"icmp slt i64 {wide}, {self.make(f'sext i32 {size} to i64')}"), fits, out)
        else:  # the two ends asked one after the other
            more = self.label()
            self.way(self.make(f"icmp slt i32 {index}, 0"), out, more)
            self.start(more)
            self.way(self.make(f"icmp sge i32 {index}, {size}"), out, fits)
            wide = None
        ways = None
        if direct:
            pass
        elif self.start(out) or rng.random() < (ends or .45):  # an index from the end
            again = self.make(f"add i32 {index}, {size}")
            low = self.make(f"icmp slt i32 {index}, 0")
            picked = self.make(f"select i1 {low}, i32 {again}, i32 {index}")
            on, last = self.label(), self.label()
            self.way(self.make(f"icmp slt i32 {picked}, 0"), self.stop(told), on)
            self.start(on)
            self.way(self.make(f"icmp sge i32 {picked}, {size}"), self.stop(told), last)
            self.start(last)
            join = self.label()
            done = act(self.place(kind, array, picked)) if act else None
            self.jump(join)
            ways = (picked, last, join, done)
        elif rng.random() < .3:  # one raise for several checks: each hands it what it tells
            if not loop.get("shared"):
                loop["shared"] = (self.label(), [])
            loop["shared"][1].append((size, index, self.here()))
            self.jump(loop["shared"][0])
        else:
            self.jump(self.stop(told))
        self.start(fits)
        if act:  # each way reads or writes the element itself
            done = act(self.place(kind, array, index))
            if ways:
                self.jump(ways[2])
                self.start(ways[2])
                done = self.make(f"phi {kind} [ {done}, label %{fits} ], [ {ways[3]}, label %{ways[1]} ]") if done else None
            return done, kind
        if ways:
            self.jump(ways[2])
            self.start(ways[2])
            index = self.make(f"phi i32 [ {index}, label %{fits} ], [ {ways[0]}, label %{ways[1]} ]")
            wide = None
        if wide is None:
            wide = self.make(f"sext i32 {index} to i64")
        buffer = self.make(f"load ptr, ptr {self.field(array, 2)}, align 8")
        return self.make(f"getelementptr inbounds {kind}, ptr {buffer}, i64 {wide}"), kind

    def place(self, kind, array, index):
        wide = self.make(f"sext i32 {index} to i64")
        return self.make(f"getelementptr inbounds {kind}, ptr {self.make(f'load ptr, ptr {self.field(array, 2)}, align 8')}, i64 {wide}")

    def read(self, loop, kind=None):
        at, kind = self.element(loop, kind)
        return self.make(f"load {kind}, ptr {at}, align {ELEMENTS[kind][1]}"), kind

    def reckon(self, loop, kind, v):
        """What a body makes of an element."""
        rng = self.rng
        for _ in range(rng.choice([0, 1, 1, 2])):
            roll = rng.random()
            other = self.read(loop, kind)[0] if roll < .3 else v if roll < .4 else None
            if kind in ("double", "float"):
                other = other or rng.choice(["0.5", "-1.0", "3.0", loop["real"] if kind == "double" else "2.0"])
                v = self.make(f"{rng.choice(['fadd', 'fadd', 'fsub', 'fmul', 'fmul', 'fdiv'] if other[0] == '%' else ['fadd', 'fsub', 'fmul'])} {kind} {v}, {other}")
                continue
            n = int(kind[1:])
            if roll < .9:
                if other is None:
                    other = rng.choice([self.constant(kind), loop["small"] if n == 32 else "3", loop["i"] if n == 32 else "1"])
                v = self.make(f"{rng.choice(['add', 'add', 'sub', 'mul', 'and', 'or', 'xor'])} {kind} {v}, {other}")
            elif roll < .95:
                v = self.make(f"{rng.choice(['shl', 'lshr', 'ashr'])} {kind} {v}, {rng.randrange(n)}")
            else:
                low = other or self.constant(kind)
                v = self.make(f"select i1 {self.make(f'icmp {rng.choice(rule.ORDERS)} {kind} {v}, {low}')}, {kind} {v}, {kind} {low}")
        return v

    def walk(self, depth=0):
        """A loop over some arrays."""
        rng = self.rng
        step = rng.choice([1] * 9 + [2, 3, -1, -1, -2])
        kinds = rng.choice([["i32"], ["i32"], ["double"], ["double"], ["i64"], ["i8"], ["i16"], ["float"], ["i32", "double"], ["i64", "i32"], ["i8", "i32"]])
        measure = f"@{rng.choice(kinds)}_{rng.randrange(MANY)}"
        size = self.make(f"load i32, ptr {self.field(measure, 0)}, align 4")
        small = self.make(f"sub i32 {self.make(f'and i32 {self.integer(32, 1)}, 7')}, {rng.choice([0, 0, 0, 2])}")
        near = rng.choice([small, size, self.make(f"sub i32 {size}, 1"), self.make(f"add i32 {small}, 30")])
        end = rng.choice([size, size, size, small, near, str(rng.randint(0, 40)), self.make(f"add i32 {size}, 1")])
        if step > 0 and rng.random() < .04:  # a bound that may have wrapped
            end = self.make(f"add i32 {self.make(f'or i32 {self.integer(32, 1)}, 2147483640')}, {rng.randint(1, 9)}")
        far = rng.random() < .06  # a counter that runs into the end of its type
        begin = "0" if rng.random() < .55 else rng.choice(["1", "2", small, "-1", "-3"])
        back = "0"
        if step < 0:
            begin, end = rng.choice([end, self.make(f"sub i32 {end}, 1"), self.make(f"sub i32 {end}, 1")]), rng.choice(["0", "0", "0", begin, "1"])
        if far:
            least = 2147483647 - rng.randint(0, 40)
            begin, end, back = (str(least), "2147483647", str(-least)) if step > 0 else (str(-least), "-2147483648", str(least))
            if rng.random() < .4:
                back = str(int(back) + rng.randint(-3, 3))
        order = rng.choice(["slt"] * 8 + ["sle", "sle", "ne", "ult"]) if step > 0 else rng.choice(["sge", "sge", "sgt", "sgt", "ne"])
        if order in ("ne", "ult") and not (step == 1 and begin == "0" and end == size or step == -1 and begin == size and end == "0"):
            order = "slt" if step > 0 else "sge"
        loop = {"kinds": kinds, "sizes": {measure: size}, "small": small, "near": near, "real": self.variable("double"), "back": back, "tame": not far, "other": None}
        exact = rng.random() < .75 and not far  # said not to wrap: it cannot, behind the test
        asked = rng.random() < (.5 if far else .8)
        wraps = far and not asked and (order in ("sle", "sge") or abs(step) > 1)  # it would go on for ever, so the body asks for its sign
        begun = {kind: self.variable(kind) for kind in ("i8", "i16", "i32", "i64")}
        before = self.here()
        head, inner, latch, leave, last = [self.label() for _ in range(5)]
        self.bad = []
        i, i2 = self.fresh(), f"%n{self.seed}.{self.names}"
        loop["i"], loop["made"] = i, [i]
        self.jump(head)
        self.start(head)
        self.emit(f"{i} = phi i32 [ {begin}, label %{before} ], [ {i2}, label %{latch} ]")
        behind = [("i32", i)]
        if rng.random() < .15:  # another counter, up or down with it
            j, j2 = self.fresh(), f"%n{self.seed}.{self.names}"
            by = rng.choice([1, -1, -1, 2])
            ends = rng.random() < .25  # it wraps, and the body asks for its sign
            self.emit(f"{j} = phi i32 [ {(-2147483640 if by < 0 else 2147483640) if ends else near if by < 0 else small}, label %{before} ], [ {j2}, label %{latch} ]")
            loop["other"], loop["by"] = (j, j2), by
            behind.append(("i32", j))
        sums = []
        cross = rng.random() < .05 and rng.choice(["i32", "i64"])  # two sums that each go on from the other, one of them near the end of its type
        bytes_ = not cross and rng.random() < .05 and rng.choice(["low", "high"])  # a sum of bytes, whose sign they have or not, near an end of its type
        for _ in range(2 if cross else 1 if bytes_ else rng.choice([0, 1, 1, 2])):
            kind = cross or bytes_ and "i32" or rng.choice(["i32", "i64", "i64"] + [k for k in kinds if k not in ("float",)])
            s = self.fresh()
            sums.append([kind, s, f"%s{self.seed}.{self.names}", None])
            start = rng.choice(["0", "0", str(rng.randint(-9, 9)), rng.choice(["9223372036854775000", "4611686018427387904", "-9223372036854775800", "4611686018427387000"]) if kind == "i64" else rng.choice(["2147483600", "2147482000", "2147480000", "-2147483640", loop["small"], "120"]) if kind == "i32" else "100", begun[kind]]) if kind != "double" else rng.choice(["0.0", loop["real"]])
            if cross:
                start = str(rng.randint(-9, 9)) if len(sums) == 2 else "2147483600" if cross == "i32" else "9223372036854775780"
            if bytes_:
                start = str(-2147483648 + rng.choice([0, 90])) if bytes_ == "low" else str(2147483647 - rng.choice([300, 700, 1500]))
            self.emit(f"{s} = phi {kind} [ {start}, label %{before} ], [ {sums[-1][2]}, label %{latch} ]")
            behind.append((kind, s))
            if kind in ("i32", "i64"):
                loop["made"].append(s if kind == "i32" else i)
        second = turned = None
        if loop["other"]:
            second, loop["other"] = loop["other"], loop["other"][0]
            if ends:
                turned, loop["other"] = second[0], None
        if rng.random() < .3 and end == size:  # the size is asked again every turn
            end = self.make(f"load i32, ptr {self.field(measure, 0)}, align 4")
        if loop["other"] and rng.random() < .3 and loop["by"] < 0:
            order, end = "slt", second[0]
            if step < 0:
                order = "sgt"
        if rng.random() < .08:  # the head writes besides
            at = self.address(32)
            old = self.make(f"load i32, ptr {at}, align 1")
            self.emit(f"store i32 {self.make(f'add i32 {old}, 1')}, ptr {at}, align 1")
        self.head_test(order, i, end, inner, leave)
        self.start(inner)
        if turned:
            on = self.label()
            self.way(self.make(f"icmp {'slt' if by > 0 else 'sgt'} i32 {turned}, 0"), self.stop(loop["made"]), on)
            self.start(on)
        if wraps:
            on = self.label()
            self.way(self.make(f"icmp {'slt' if step > 0 else 'sgt'} i32 {i}, 0"), self.stop(loop["made"]), on)
            self.start(on)
        if depth == 0 and rng.random() < .15:
            self.assign()
        for _ in range(0 if wraps and rng.random() < .5 else rng.choice([1, 1, 1, 2, 3])):  # an element's check would end it first
            roll = rng.random()
            if roll < .5:
                v, kind = self.read(loop)
                v = self.reckon(loop, kind, v)
                for s in sums:
                    if s[3] is None and rng.random() < .8:
                        s[3] = self.gather(loop, s, kind, v)
                if rng.random() < .4:
                    at, kind = self.element(loop, kind)
                    self.emit(f"store {kind} {v}, ptr {at}, align {ELEMENTS[kind][1]}")
            elif roll < .56:  # an element written over with itself and one of the array the loop walks, whose own check says nothing
                kind, k = measure[1:].rsplit("_", 1)[0], rng.choice([i, i, self.total(rng.choice(["add", "sub"]), i, rng.choice(["1", "4"]), loop["made"])])
                this = (f"@{kind}_{rng.randrange(MANY)}", k)
                align = ELEMENTS[kind][1]

                def fetch(at):
                    return self.make(f"load {kind}, ptr {at}, align {align}")

                def put(at):
                    self.emit(f"store {kind} {v}, ptr {at}, align {align}")

                old = self.element(loop, kind, this, .8, fetch)[0]
                v = self.element(loop, kind, (measure, i), .9, fetch)[0]
                v = self.make(f"{'fadd' if kind in ('double', 'float') else rng.choice(['add', 'xor', 'sub'])} {kind} {old}, {v}")
                self.element(loop, kind, this, .8, put)
            elif roll < .85:  # one element written with what was made of others
                kind = rng.choice(kinds)
                v = self.reckon(loop, kind, self.read(loop, kind)[0])
                at, kind = self.element(loop, kind)
                if rng.random() < .4:
                    old = self.make(f"load {kind}, ptr {at}, align {ELEMENTS[kind][1]}")
                    v = self.make(f"{'fadd' if kind in ('double', 'float') else 'add'} {kind} {old}, {v}")
                self.emit(f"store {kind} {v}, ptr {at}, align {ELEMENTS[kind][1]}")
            elif roll < .9:
                on, arm = self.label(), self.label()
                self.way(self.truth(), arm, on)
                self.start(arm)
                if rng.random() < .4:
                    self.emit(f"call void (i64) @deal(i64 {self.make(f'sext i32 {i} to i64')})")
                else:
                    self.assign()
                self.jump(on)
                self.start(on)
            elif roll < .96:  # a way out of its own
                v, kind = self.read(loop)
                quit_, on = self.label(), self.label()
                if kind[0] == "i" and rng.random() < .5:  # asked for some numbers in turn, as a switch is
                    for number in rng.sample(range(-4, 9), rng.choice([3, 4])):
                        ask = self.label()
                        self.way(self.make(f"icmp eq {kind} {v}, {number}"), quit_, ask)
                        self.start(ask)
                    self.jump(on)
                else:
                    self.way(self.make(f"{'fcmp ogt' if kind in ('double', 'float') else 'icmp sgt'} {kind} {v}, {'2.0' if kind in ('double', 'float') else '60'}"), quit_, on)
                self.start(quit_)
                self.keep("i32", i)
                self.jump(last)
                self.start(on)
            else:
                array = f"@{rng.choice(kinds)}_{rng.randrange(MANY)}"
                less = rng.choice([self.make(f"and i32 {rng.choice([small, i])}, 31"), "5"])
                self.emit(f"store i32 {less}, ptr {self.field(array, 0)}, align 4")
        if bytes_:
            v = self.make(f"mul i32 {i}, {rng.choice([37, 150, 203])}")
            if bytes_ == "low":
                low = self.make(f"urem i32 {v}, 200")
                v = self.make(f"sext i8 {self.make(f'trunc i32 {low} to i8')} to i32")
            else:
                low = self.make(f"trunc i32 {v} to i8")
                v = self.make(f"zext i8 {self.make(f'or i8 {low}, -128')} to i32")
            sums[0][3] = self.checked_sum(32, "sadd", sums[0][1], v, loop["made"])
        for s in sums:
            if cross:
                s[3] = self.checked_sum(int(cross[1:]), "sadd", s[1], rng.choice(["1", "3", "9"]), loop["made"])
            s[3] = s[3] or (self.gather(loop, s, "i32", i) if s[0] in ("i32", "i64") else s[1])
        if rng.random() < (.5 if far else .1):
            self.keep("i32", self.total(rng.choice(["add", "add", "sub"]), i, rng.choice(["1", "3", "7", "-3"]) if far else "1", loop["made"]))
        self.jump(latch)
        self.start(latch)
        if second:
            self.emit(f"{second[1]} = add i32 {second[0]}, {loop['by']}")
        if cross or len(sums) == 2 and sums[0][0] == sums[1][0] and rng.random() < .4:  # each goes on from the other
            sums[0][3], sums[1][3] = sums[1][3], sums[0][3]
        for kind, _, s2, v in sums:
            self.emit(f"{s2} = {'fadd double' if kind == 'double' else f'add {kind}'} {v}, {'-0.0' if kind == 'double' else 0}")
        if exact:
            self.emit(f"{i2} = add nsw i32 {i}, {step}")
            self.jump(head)
        elif asked:
            v = self.make(f"intrinsic llvm.sadd.with.overflow.i32(i32 {i}, i32 {step})")
            self.emit(f"{i2} = extractvalue {{ i32, i1 }} {v}, 0")
            self.way(self.expect(self.make(f"extractvalue {{ i32, i1 }} {v}, 1")), self.stop(loop["made"]), head)
        else:
            self.emit(f"{i2} = add i32 {i}, {step}")
            self.jump(head)
        bad, self.bad = self.bad, []
        for name, made in bad:
            self.start(name)
            self.raising(*[self.make(f"sext i32 {v} to i64") for v in rng.sample(made, 1)])
        if loop.get("shared"):
            self.start(loop["shared"][0])
            told = [self.make(f"phi i32 {', '.join(f'[ {one[k]}, label %{one[2]} ]' for one in loop['shared'][1])}") for k in range(2)]
            self.raising(self.make(f"sext i32 {self.make(f'mul i32 {told[0]}, {told[1]}')} to i64"))
        self.start(leave)
        self.jump(last)
        self.start(last)
        for kind, v in behind:
            if rng.random() < .7:
                self.keep_real(v) if kind == "double" else self.keep(kind, v)

    def head_test(self, order, i, end, inner, leave):
        if self.rng.random() < .75:
            self.way(self.make(f"icmp {order} i32 {i}, {end}"), inner, leave)
        elif self.rng.random() < .5 or order == "ult":
            self.way(self.make(f"icmp {FLIP[order]} i32 {i}, {end}"), leave, inner)
        else:
            self.way(self.make(f"icmp {order} i64 {self.make(f'sext i32 {i} to i64')}, {self.make(f'sext i32 {end} to i64')}"), inner, leave)

    def gather(self, loop, one, kind, v):
        """A sum, or the least or the greatest, of the kind it is kept in."""
        rng, (to, s, _, _) = self.rng, one
        if to == "double":
            if kind == "float":
                v = self.make(f"fpext float {v} to double")
            elif kind != "double":
                v = self.make(f"sitofp {kind} {v} to double")
            return self.make(f"fadd double {s}, {v}")
        if kind in ("double", "float"):
            v, kind = loop["i"], "i32"
        n, m = int(to[1:]), int(kind[1:])
        was = v
        if n != m:
            v = self.make(f"{rng.choice(['sext', 'sext', 'zext']) if m < n else 'trunc'} {kind} {v} to {to}")
        roll = rng.random()
        if n >= 32 and rng.random() < .06:  # there and back: the sum on the way may wrap, and then the other does too
            far = rng.choice([100, 1000, 60000])
            return self.checked_sum(n, "ssub", self.make(f"add i{n} {s}, {far}"), str(far - rng.choice([0, 1, -1])), loop["made"])
        if n >= 32 and rng.random() < .35:  # little on every turn: a count, a byte's sum
            v = self.make(f"zext i1 {self.make(f'icmp {rng.choice(rule.ORDERS)} i{n} {v}, {rng.choice([0, 3, 9])}')} to i{n}") if rng.random() < .5 else self.make(f"and i{n} {v}, {rng.choice([1, 15, 255])}")
            if n >= 32 and rng.random() < .12:  # a byte with a sign of what has none
                low = self.make(f"urem i{n} {v}, 200")
                v = self.make(f"sext i8 {self.make(f'trunc i{n} {low} to i8')} to i{n}")
            if m < n and rng.random() < .15:  # a number less than zero is much without its sign
                v = self.make(f"lshr i{n} {self.make(f'sext {kind} {was} to {to}')}, {rng.choice([1, 4])}")
            if rng.random() < .2:
                v = self.make(f"sub i{n} {v}, {rng.choice([1, 9])}")
            roll *= .5
            if roll < .3 and rng.random() < .3:
                s = self.checked_sum(n, "sadd", s, rng.choice(["1", "-1", "5"]), loop["made"])
        if roll < .3 and n >= 32:
            return self.checked_sum(n, rng.choice(["sadd", "sadd", "ssub"]), s, v, loop["made"])
        if roll < .8:
            return self.make(f"{rng.choice(['add', 'add', 'add', 'xor', 'sub', 'or'])} {to} {s}, {v}")
        return self.make(f"select i1 {self.make(f'icmp {rng.choice(rule.ORDERS)} {to} {v}, {s}')}, {to} {v}, {to} {s}")

    def keep_real(self, v):
        """No number is one bit pattern on one processor and another on the next."""
        self.keep("double", self.make(f"select i1 {self.make(f'fcmp ord double {v}, {v}')}, double {v}, double 7.0"))

    def long(self):
        """A walk by a counter of 64 bits, up or down, to a bound that may be any number of so many."""
        rng, up = self.rng, self.rng.random() < .7
        kind = rng.choice(["i32", "i64", "double", "i8"])
        arrays = [f"@{kind}_{rng.randrange(MANY)}" for _ in range(rng.randint(1, 2))]
        sizes = [self.make(f"sext i32 {self.make(f'load i32, ptr {self.field(array, 0)}, align 4')} to i64") for array in arrays]
        wild = self.variable("i64")
        some = self.make(f"and i64 {self.variable('i64')}, 31")
        ends = ["9223372036854775807", wild, some, sizes[0], self.make(f"add i64 {sizes[0]}, 1")]
        if up:
            begin, end, step, order = rng.choice(["0", "0", some, "-2", "9223372036854775800"]), rng.choice(ends), rng.choice([1, 1, 2]), "slt"
        else:
            begin, end, step, order = rng.choice([some, sizes[0], self.make(f"sub i64 {sizes[0]}, 1"), "-9223372036854775800"]), rng.choice(["0", "0", "-9223372036854775808", wild]), -1, rng.choice(["sge", "sgt"])
        most = None
        if up and begin != "9223372036854775800" and rng.random() < .3:  # the counter and a number, below one that may be the least there is
            most = rng.choice([wild, self.make(f"or i64 {self.make(f'and i64 {wild}, 3')}, -9223372036854775808")])
        before = self.here()
        head, inner, latch, leave = [self.label() for _ in range(4)]
        self.bad = []
        i, i2 = self.fresh(), f"%n{self.seed}.{self.names}"
        self.jump(head)
        self.start(head)
        self.emit(f"{i} = phi i64 [ {begin}, label %{before} ], [ {i2}, label %{latch} ]")
        self.way(self.make(f"icmp {order} i64 {i}, {end}"), inner, leave)
        self.start(inner)
        v = "1" if kind != "double" else "1.0"
        if most:
            on = self.label()
            self.way(self.make(f"icmp slt i64 {self.make(f'add nsw i64 {i}, 3')}, {most}"), on, self.stop([]))
            self.start(on)
        for array, size in zip(arrays, sizes):
            at = i
            if rng.random() < .5:
                at = self.checked_sum(64, rng.choice(["sadd", "ssub"]), i, rng.choice(["1", "3"]), []) if rng.random() < .5 else self.make(f"add i64 {i}, {rng.choice(['1', '-1'])}")
            fits = self.label()
            self.way(self.make(f"icmp ult i64 {at}, {size}"), fits, self.stop([]))
            self.start(fits)
            place = self.make(f"getelementptr inbounds {kind}, ptr {self.make(f'load ptr, ptr {self.field(array, 2)}, align 8')}, i64 {at}")
            old = self.make(f"load {kind}, ptr {place}, align {ELEMENTS[kind][1]}")
            v = self.make(f"{'fadd' if kind == 'double' else 'add'} {kind} {old}, {v}")
            if rng.random() < .7:
                self.emit(f"store {kind} {v}, ptr {place}, align {ELEMENTS[kind][1]}")
        self.jump(latch)
        self.start(latch)
        checked = self.make(f"intrinsic llvm.sadd.with.overflow.i64(i64 {i}, i64 {step})")
        self.emit(f"{i2} = extractvalue {{ i64, i1 }} {checked}, 0")
        self.way(self.expect(self.make(f"extractvalue {{ i64, i1 }} {checked}, 1")), self.stop([]), head)
        bad, self.bad = self.bad, []
        for name, _ in bad:
            self.start(name)
            self.raising(i)
        self.start(leave)
        self.keep("i64", i)

    def lanes(self, widen=False):
        """A loop that does the same to every element: buffers and bound read ahead of it, no way out but its test. What it touches may
        meet on the way: one buffer twice, a few elements or bytes apart, or two that lie on each other. With `widen`, it also sums
        numbers extended to twice their width."""
        rng = self.rng
        kinds = rng.choice([["i8"], ["i16"], ["i32"], ["i32"], ["i8", "i16"], ["i16", "i32"]] if widen else
                           [["i32"], ["i32"], ["i64"], ["i8"], ["i16"], ["double"], ["double"], ["float"], ["i32", "i64"], ["i8", "i32"], ["i16", "i32"], ["i8", "i16"]])
        wide = rng.random() < .25  # a counter of 64 bits
        most = lambda v: self.make(f"select i1 {self.make(f'icmp slt i32 {v}, 90')}, i32 {v}, i32 90")
        small = self.make(f"and i32 {self.integer(32, 1)}, 7")
        size = most(self.make(f"load i32, ptr {self.field(f'@{rng.choice(kinds)}_{rng.randrange(MANY)}', 0)}, align 4"))
        order = rng.choice(["slt"] * 7 + ["sle", "ult"])
        ends = [size, size, size, self.make(f"and i32 {self.integer(32, 1)}, 63"), str(rng.choice([4, 8, 15, 16, 31, 32, 33, 70])), self.make(f"sub i32 {size}, {rng.choice([1, 2, 40])}")]
        end = rng.choice(ends[:-1] if order == "ult" else ends)  # below zero it would be a great one
        begin = rng.choice(["0", "0", "0", "1", "2", "-2", small, self.make(f"sub i32 {small}, 4")])
        bases = []
        for _ in range(rng.choice([1, 2, 2, 3, 3])):
            kind = rng.choice(kinds)
            old = [base for base in bases if base[1] == kind]
            if old and rng.random() < .35:  # the one before it, moved by some elements or bytes
                near = rng.choice(old)[0]
                if rng.random() < .6 or kind in ("double", "float"):
                    at = self.make(f"getelementptr inbounds {kind}, ptr {near}, i64 {rng.choice([1, 2, 3, 4, 5, 8, 17, -1, -2, -4])}")
                else:
                    by = rng.choice([small, self.make(f"sub i32 0, {small}")])
                    at = self.make(f"getelementptr inbounds i8, ptr {near}, i64 {self.make(f'sext i32 {by} to i64')}")
            else:
                at = self.make(f"load ptr, ptr {self.field(f'@{kind}_{rng.randrange(MANY)}', 2)}, align 8")
            bases.append((at, kind))
        same = {kind: self.variable(kind) if kind != "float" else self.make(f"fptrunc double {self.variable('double')} to float") for kind in dict.fromkeys(kinds + ["i32", "i64"])}
        many = held = []
        if wide and rng.random() < .15:  # more read at once than there are registers for
            kinds, many = ["i32"], [self.make(f"xor i32 {same['i32']}, {k}") for k in (1, 6, 9, 77, 300)]
            whole = self.make(f"load ptr, ptr {self.field(f'@i32_{rng.randrange(MANY)}', 2)}, align 8")
            held = [self.make(f"getelementptr inbounds i32, ptr {whole}, i64 {k}") for k in rng.sample(range(-9, 9), 10)]
        shift, far = self.make(f"sext i32 {small} to i64"), False
        begun, sums = {}, []
        for kind in kinds:
            if many or kind[0] == "i" and rng.random() < .5:
                sums.append([kind, self.fresh(), f"%s{self.seed}.{self.names}", rng.choice(["add", "add", "add", "xor", "or", "and"])])
                begun[sums[-1][1]] = rng.choice([same[kind], "0", "-1"])
        halves = {}  # of a widened sum: the kind of the numbers it extends
        for _ in range(rng.choice([1, 1, 2]) if widen else 0):
            narrow = rng.choice(kinds)
            if all(kind != narrow for _, kind in bases):
                bases.append((self.make(f"load ptr, ptr {self.field(f'@{narrow}_{rng.randrange(MANY)}', 2)}, align 8"), narrow))
            sums.append([f"i{2 * int(narrow[1:])}", self.fresh(), f"%s{self.seed}.{self.names}", rng.choice(["add", "add", "add", "xor", "or", "and"])])
            begun[sums[-1][1]] = rng.choice(["0", "-1", "100"])
            halves[sums[-1][1]] = narrow
        if wide:
            begin = self.make(f"sext i32 {begin} to i64") if begin[0] == "%" else begin
            end = rng.choice(["-9223372036854775808", "-9223372036854775790"]) if rng.random() < .06 and order != "ult" else self.make(f"sext i32 {end} to i64") if end[0] == "%" else end
            if rng.random() < .1 and order == "slt":  # near the end of its type
                begin = self.make(f"or i64 {self.make(f'and i64 {shift}, 7')}, 9223372036854775{rng.choice([800, 792, 776])}")
                end = rng.choice(["9223372036854775807"] * 3 + ["-9223372036854775803", "-9223372036854775790"])
                shift, far = self.make(f"sub i64 0, {begin}"), True
        of = "i64" if wide else "i32"
        before = self.here()
        head, inner, leave = [self.label() for _ in range(3)]
        i, i2 = self.fresh(), f"%n{self.seed}.{self.names}"
        self.jump(head)
        self.start(head)
        self.emit(f"{i} = phi {of} [ {begin}, label %{before} ], [ {i2}, label %{inner} ]")
        for kind, s, s2, _ in sums:
            self.emit(f"{s} = phi {kind} [ {begun[s]}, label %{before} ], [ {s2}, label %{inner} ]")
        test = self.make(f"icmp {order} {of} {i}, {end}") if wide or rng.random() < .6 else self.make(f"icmp {order} i64 {self.make(f'sext i32 {i} to i64')}, {self.make(f'sext i32 {end} to i64')}")
        self.way(test, inner, leave)
        self.start(inner)
        at = i if wide else self.make(f"sext i32 {i} to i64")

        def place(base, kind):
            roll = rng.random()
            index = at
            if far:
                index = self.make(f"add i64 {at}, {shift}")
            elif roll < .15:
                index = self.make(f"add nsw i64 {at}, {rng.choice([1, 2, 3, -1, -2, 5])}")
            elif roll < .2 and not wide:
                by = rng.choice(["1", "-1", small])
                index = self.make(f"sext i32 {self.make(f'add nsw i32 {i}, {by}')} to i64")
            elif roll < .25:
                index = self.make(f"add nsw i64 {shift}, {at}")
            elif roll < .28:  # not one after the other
                index = rng.choice([shift, self.make(f"sub nsw i64 {shift}, {at}"), self.make(f"shl nsw i64 {at}, 1")])
            # Not a double read across two others: the bits of what is no number are one processor's.
            step = kind if rng.random() < .96 or kind in ("double", "float") else rng.choice(["i32", "i64", "i16"])
            return self.make(f"getelementptr inbounds {step}, ptr {base}, i64 {index}")

        def turned(v, kind, to):
            if kind == to or to in ("double", "float") or kind in ("double", "float"):
                return v if kind == to else same[to]
            n, m = int(kind[1:]), int(to[1:])
            return self.make(f"{rng.choice(['sext', 'zext']) if n < m else 'trunc'} {kind} {v} to {to}")

        had = [(same[kind], kind) for kind in kinds]
        for step in range(0 if many else rng.choice([1, 2, 3, 3, 4, 5, 6])):
            base, kind = rng.choice(bases)
            if step == 0 or rng.random() < .45:
                had.append((self.make(f"load {kind}, ptr {place(base, kind)}, align 1"), kind))
                continue
            v, had_kind = rng.choice(had[-3:])
            v = turned(v, had_kind, kind)
            if rng.random() < .8:
                other, other_kind = rng.choice(had)
                other = turned(other, other_kind, kind)
                if kind in ("double", "float"):
                    v = self.make(f"{rng.choice(['fadd', 'fsub', 'fmul', 'fdiv'])} {kind} {v}, {other}")
                elif rng.random() < .75:
                    v = self.make(f"{rng.choice(['add', 'add', 'sub', 'mul', 'and', 'or', 'xor'])} {kind} {v}, {rng.choice([other, other, self.constant(kind)])}")
                else:
                    v = self.make(f"{rng.choice(['shl', 'lshr', 'ashr'])} {kind} {v}, {rng.randrange(int(kind[1:]))}")
                had.append((v, kind))
            if rng.random() < .6:
                self.emit(f"store {kind} {v}, ptr {place(rng.choice([b for b in bases if b[1] == kind])[0], kind)}, align 1")
        if many:
            v, *read = [self.make(f"load i32, ptr {self.make(f'getelementptr inbounds i32, ptr {one}, i64 {at}')}, align 1") for one in held]
            for k, one in enumerate(rng.sample(read, len(read)) + many):
                v = self.make(f"{('add', 'mul', 'xor')[k % 3]} i32 {v}, {one}")
            had = [(v, "i32")]
        for kind, s, s2, name in sums:
            if s in halves:
                narrow, at_sum = halves[s], s
                last = rng.choice([1, 1, 2]) - 1
                for term in range(last + 1):
                    old = [v for v, k in had[-3:] if k == narrow]
                    v = rng.choice(old) if old and rng.random() < .5 else self.make(f"load {narrow}, ptr {place(rng.choice([b for b in bases if b[1] == narrow])[0], narrow)}, align 1")
                    v = self.make(f"{rng.choice(['sext', 'zext'])} {narrow} {v} to {kind}")
                    op = rng.choice(["add", "sub"]) if name == "add" else name
                    sides = f"{at_sum}, {v}" if op == "sub" or rng.random() < .5 else f"{v}, {at_sum}"
                    if term == last:
                        self.emit(f"{s2} = {op} {kind} {sides}")
                    else:
                        at_sum = self.make(f"{op} {kind} {sides}")
                continue
            v, had_kind = rng.choice(had[-3:])
            v = turned(v, had_kind, kind)
            roll = rng.random()
            if roll < .3:
                s = self.make(f"{name if name != 'add' else rng.choice(['add', 'sub'])} {kind} {s}, {turned(*rng.choice(had), kind)}")
            elif roll < .38:
                s = self.make(f"{rng.choice(['add', 'xor', 'and', 'sub'])} {kind} {turned(*rng.choice(had), kind)}, {s}")
            if rng.random() < .1:
                self.emit(f"store {kind} {s}, ptr {self.make(f'getelementptr inbounds {kind}, ptr {bases[0][0]}, i64 {at}')}, align 1")
            self.emit(f"{s2} = {name} {kind} {s}, {v}" if name in ("or", "and") or rng.random() < .7 else f"{s2} = {'sub' if name == 'add' and rng.random() < .5 else name} {kind} {v}, {s}")
        self.emit(f"{i2} = add nsw {of} {i}, 1")
        self.jump(head)
        self.start(leave)
        self.keep(of, i)
        for kind, s, _, _ in sums:
            self.keep(kind, s)

    def nested(self):
        """A loop in a loop of few turns: what is made ahead of the inner one may be made ahead of both."""
        rng = self.rng
        before = self.here()
        head, inner, latch, end = [self.label() for _ in range(4)]
        self.jump(head)
        self.start(head)
        o, o2 = self.fresh(), f"%n{self.seed}.{self.names}"
        self.emit(f"{o} = phi i32 [ 0, label %{before} ], [ {o2}, label %{latch} ]")
        self.way(self.make(f"icmp slt i32 {o}, {rng.randint(0, 4)}"), inner, end)
        self.start(inner)
        slot = self.slot("i32")
        if rng.random() < .6:
            self.emit(f"store i32 {o}, ptr {slot}, align 4")
        self.walk(1)
        if rng.random() < .3:
            self.walk(1)
        self.jump(latch)
        self.start(latch)
        self.emit(f"{o2} = add nsw i32 {o}, 1")
        self.jump(head)
        self.start(end)

    def build(self):
        self.bad = []
        super().build()

    def statement(self, depth):
        if depth > 1 or self.rng.random() < .25:
            super().statement(depth)
            return
        self.budget -= 5
        self.rng.choice([self.walk, self.walk, self.walk, self.lanes, self.lanes, self.lanes, self.nested, self.long])()


def module(first, last):
    return rule.module(first, last, LoopFunction, HEADER)


def for_target(text, target):
    return rule.for_target(text, target)


def sources():
    """The C files: the arrays, dealt out before every run over two stretches of memory, and what lies there counted after it."""
    made = rule.sources()
    arrays = "\n".join(f"struct array {kind}_{k};" for kind in ELEMENTS for k in range(MANY))
    rows = ",\n".join(f"  {{&{kind}_{k}, {ELEMENTS[kind][1]}, {int(kind in ('double', 'float'))}}}" for kind in ELEMENTS for k in range(MANY))
    made["helpers"] = made["helpers"].replace("void ABI poke(", """struct array { int32_t size, room; void *at; };
""" + arrays + """
static struct { struct array *one; int width, real; } const all[] = {
""" + rows + """
};
uint8_t numbers[8192] __attribute__((aligned(16))); double reals[512]; float halves[512];
/* The arrays of numbers lie in one stretch, those of a float's width in one of their own: two of them may be one, or meet. */
void ABI deal(int64_t n) {
  uint64_t x = (uint64_t)n * 0x9e3779b97f4a7c15u + 88172645463325252u;
#define NEXT (x ^= x << 13, x ^= x >> 7, x ^= x << 17)
  uint64_t drawn = NEXT; int32_t common = (int32_t)(drawn % (x & 3 << 20 ? 34 : 90));
  for (int k = 0; k < (int)(sizeof all / sizeof all[0]); k++) {
    struct array *a = all[k].one; uint64_t r = NEXT;
    a->size = r % 3 ? common : (int32_t)(r / 64 % 34); a->room = a->size;
    uint64_t at = (r >> 40) % 4 == 0 ? 0 : (r >> 32) % 4 == 0 ? (r >> 44) % 6 : (r >> 44) % 200;
    a->at = !all[k].real ? (void *)(numbers + 2048 + at * (uint64_t)all[k].width) : all[k].width == 8 ? (void *)(reals + 128 + at) : (void *)(halves + 128 + at); }
  LEVEL; SPOIL; }
void fill(uint64_t x) {
  for (int k = 0; k < 8192; k += 8) { uint64_t v = NEXT; if (x & 64) v &= 0x0f0f0f0f0f0f0f0fu; memcpy(numbers + k, &v, 8); }
  for (int k = 0; k < 512; k++) { reals[k] = (double)(int32_t)(NEXT % 64) / 8 - 3; halves[k] = (float)(int32_t)(NEXT % 64) / 8 - 3; } }
uint64_t count(uint64_t h) {
  for (int k = 0; k < 8192; k += 8) { uint64_t v; memcpy(&v, numbers + k, 8); h = (h ^ v) * 1099511628211u; }
  for (int k = 0; k < 512; k++) { uint64_t v = 7; uint32_t w = 7; if (reals[k] == reals[k]) memcpy(&v, reals + k, 8); if (halves[k] == halves[k]) memcpy(&w, halves + k, 4); h = (h ^ v ^ (uint64_t)w << 32) * 1099511628211u; }
  for (int k = 0; k < (int)(sizeof all / sizeof all[0]); k++) h = (h ^ (uint32_t)all[k].one->size) * 1099511628211u;
  return h; }
#undef NEXT
void ABI poke(""", 1)
    made["main"] = made["main"].replace("int main(int argc", "void ABI deal(int64_t n); void fill(uint64_t x); uint64_t count(uint64_t h);\nint main(int argc", 1) \
        .replace("      uint64_t r = setjmp", "      fill(x); deal((int64_t)(x >> 7));\n      uint64_t r = setjmp", 1).replace("      h = (h ^ r) * 1099511628211u;\n", "      h = count((h ^ r) * 1099511628211u);\n", 1)
    return made
