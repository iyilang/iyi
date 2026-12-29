"""Random functions around what is read again: objects with fields of every width, two or three of them in one block of memory where they
may be one another or lie across each other, read and written in loops, on both sides of a test, behind calls that write the block and
behind stores through another address. What holds an object is one of them for the whole function, one picked anew every turn, or one
that a turn hands to the next. Between two reads of a field stand calls: of functions of the module that write one object and read
another, which the inliner takes, and of functions in C that write the object they are given, or the one they were given long before, as
another task would; and atomic operations. An object may be on the frame, and may be reached through a pointer read from memory; and what is an array or an element's address,
as a flag says, is read as the one and written as the other; and what is an object or a short one at the end of the memory there is,
as a flag says, is read as the short one where it is that. Beside them stand loops of a few turns that their own numbers count. Kind `field` of
native_code_flow.py."""
import native_code_flow as code

CELL = "%Cell"
FIELDS = [("i32", 0), ("i32", 4), ("i64", 8), ("i64", 16), ("double", 24), ("i8", 32), ("i16", 34), ("i32", 36)]
HEADER = code.HEADER + f"{CELL} = type {{ {', '.join(kind for kind, _ in FIELDS)} }}\n"
HEADER += """%"Array(Int32)" = type { i32, i32, ptr }
%Short = type { i32, i32 }
declare external ptr @edge()
declare external void @hold(ptr)
declare external void @other(i64)
declare external void @touch(ptr, i64)

define internal void @bump(ptr %p, i32 %v) {
entry:
  %at = getelementptr inbounds %Cell, ptr %p, i32 0, i32 1
  %old = load i32, ptr %at, align 1
  %new = add i32 %old, %v
  store i32 %new, ptr %at, align 1
  ret void
}

define internal i32 @swap(ptr %p, ptr %q) {
entry:
  %at = getelementptr inbounds %Cell, ptr %p, i32 0, i32 7
  %to = getelementptr inbounds %Cell, ptr %q, i32 0, i32 0
  %one = load i32, ptr %at, align 1
  %two = load i32, ptr %to, align 1
  store i32 %one, ptr %to, align 1
  store i32 %two, ptr %at, align 1
  %again = load i32, ptr %to, align 1
  ret i32 %again
}

define internal i64 @along(ptr %p, ptr %q) {
entry:
  br label %head
head:
  %k = phi i32 [ 0, label %entry ], [ %next, label %body ]
  %sum = phi i64 [ 0, label %entry ], [ %more, label %body ]
  %at = getelementptr inbounds %Cell, ptr %p, i32 0, i32 1
  %last = load i32, ptr %at, align 1
  %low = and i32 %last, 3
  %on = icmp slt i32 %k, %low
  br i1 %on, label %body, label %end
body:
  %from = getelementptr inbounds %Cell, ptr %p, i32 0, i32 2
  %v = load i64, ptr %from, align 1
  %more = add i64 %sum, %v
  %into = getelementptr inbounds %Cell, ptr %q, i32 0, i32 2
  store i64 %more, ptr %into, align 1
  %next = add nsw i32 %k, 1
  br label %head
end:
  ret i64 %sum
}
"""
VIEW = 'getelementptr inbounds %"Array(Int32)", ptr'
ORDERS = ["eq", "ne", "ult", "ugt", "slt", "sgt"]


class FieldFunction(code.Function):
    shuffle = True
    places = ()

    # Addresses

    def object(self):
        """An object's address, for the whole function."""
        rng, roll = self.rng, self.rng.random()
        if roll < .12:  # on the frame
            made = self.own_slot(CELL)
            for k in range(5):
                self.emit(f"store i64 {self.integer(64, 0)}, ptr {self.make(f'getelementptr inbounds i8, ptr {made}, i64 {8 * k}')}, align 8")
            self.framed = True
            return made
        if self.objects and not self.framed and roll < .2:
            return self.make(f"select i1 {self.truth()}, ptr {rng.choice(self.objects)}, ptr {rng.choice(self.objects)}")
        if self.objects and not self.framed and roll < .33:  # across another
            return self.make(f"getelementptr inbounds i8, ptr {rng.choice(self.objects)}, i64 {rng.choice([4, 8, 16, 32, 40])}")
        if roll < .6:
            return self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 50) * 8}")
        return self.make(f"getelementptr inbounds i8, ptr %m, i64 {self.make(f'and i64 {self.integer(64, 1)}, {rng.choice([8, 40, 120, 248])}')}")

    def field(self, holder, k):
        """The address of a field: by the struct, by its distance, or through the number of the address."""
        kind, at = FIELDS[k]
        roll = self.rng.random()
        if roll < .8:
            return self.make(f"getelementptr inbounds {CELL}, ptr {holder}, i32 0, i32 {k}")
        if roll < .92:
            return self.make(f"getelementptr inbounds i8, ptr {holder}, i64 {at}") if at else holder
        return self.make(f"inttoptr i64 {self.make(f'add i64 {self.make(f'ptrtoint ptr {holder} to i64')}, {at}')} to ptr")

    def holder(self):
        return self.rng.choice(self.near) if self.near and self.rng.random() < .8 else self.rng.choice(self.objects)

    def pick(self):
        return self.rng.choice(self.liked) if self.rng.random() < .75 else self.rng.randrange(len(FIELDS))

    # Reads and writes

    def number(self, kind, v):
        if kind == "double":
            return self.make(f"bitcast double {v} to i64")
        return v if kind == "i64" else self.make(f"{self.rng.choice(['sext', 'zext'])} {kind} {v} to i64")

    def got(self, holder, k):
        kind = FIELDS[k][0]
        return self.make(f"load {kind}, ptr {self.field(holder, k)}, align {self.rng.choice([1, 4]) if kind != 'i8' else 1}")

    def take(self, holder=None):
        """A field into the sum."""
        k = self.pick()
        v = self.number(FIELDS[k][0], self.got(holder or self.holder(), k))
        old = self.make(f"load i64, ptr {self.sum}, align 8")
        self.emit(f"store i64 {self.make(f'{self.rng.choice(['add', 'xor', 'sub'])} i64 {self.make(f'mul i64 {old}, {self.rng.choice([1, 3, 31])}')}, {v}')}, ptr {self.sum}, align 8")

    def give(self, holder=None):
        """A field written: with itself and a number, with another, with the sum."""
        rng, k, holder = self.rng, self.pick(), holder or self.holder()
        kind = FIELDS[k][0]
        if kind == "double":
            v = self.make(f"bitcast i64 {self.make(f'load i64, ptr {self.sum}, align 8')} to double")
        elif rng.random() < .6:
            v = self.make(f"{rng.choice(['add', 'add', 'sub', 'xor'])} {kind} {self.got(holder, k)}, {rng.choice([1, 1, -1, 3, 10])}")
        else:
            wide = self.make(f"load i64, ptr {self.sum}, align 8")
            v = wide if kind == "i64" else self.make(f"trunc i64 {wide} to {kind}")
        self.emit(f"store {kind} {v}, ptr {self.field(holder, k)}, align 1")

    def through(self, holder):
        """The same object by a pointer read from memory."""
        self.places.append(f"%at{len(self.places)}")
        at = self.places[-1]
        self.emit(f"store ptr {holder}, ptr {at}, align 8")
        if self.rng.random() < .3:
            self.outside()
        return self.make(f"load ptr, ptr {at}, align 8")

    def outside(self):
        """A write by a function: one in C, of an object it is given or was given before, or one the inliner takes."""
        rng, roll, one, two = self.rng, self.rng.random(), self.holder(), self.rng.choice(self.objects)
        if roll < .25:
            self.emit(f"call void (ptr, i64) @touch(ptr {one}, i64 {self.integer(64, 0)})")
        elif roll < .5:
            self.emit(f"call void (i64) @other(i64 {self.integer(64, 0)})")
        elif roll < .7:
            self.emit(f"call void (ptr, i32) @bump(ptr {two}, i32 {rng.choice([1, 1, -1, 5])})")
        else:
            v = self.make(f"call i32 (ptr, ptr) @swap(ptr {one}, ptr {two})") if roll < .85 else None
            v = self.make(f"sext i32 {v} to i64") if v else self.make(f"call i64 (ptr, ptr) @along(ptr {one}, ptr {two})")
            self.emit(f"store i64 {self.make(f'add i64 {self.make(f'load i64, ptr {self.sum}, align 8')}, {v}')}, ptr {self.sum}, align 8")

    def atomic(self):
        """An operation other threads see in its order."""
        rng, roll = self.rng, self.rng.random()
        k = rng.choice([0, 1, 7])
        at = self.make(f"getelementptr inbounds {CELL}, ptr {self.holder()}, i32 0, i32 {k}")
        if roll < .2:
            self.emit("fence seq_cst")
        elif roll < .4:
            self.emit(f"store i32 {self.integer(32, 0)}, ptr {at}, align 4 atomic {rng.choice(['release', 'monotonic', 'seq_cst'])}")
        else:
            v = self.make(f"load i32, ptr {at}, align 4 atomic {rng.choice(['acquire', 'monotonic', 'seq_cst'])}") if roll < .6 else \
                self.make(f"atomicrmw {rng.choice(['add', 'xchg', 'or'])} ptr {at}, i32 {rng.choice([1, 2, -1])}, align 4 seq_cst")
            self.emit(f"store i64 {self.make(f'xor i64 {self.make(f'load i64, ptr {self.sum}, align 8')}, {self.make(f'sext i32 {v} to i64')}')}, ptr {self.sum}, align 8")

    def guise(self):
        """An array or the address of an element, as a flag says, read as the one and written as the other between two reads of an element."""
        rng = self.rng
        k, tag = rng.randrange(3), self.asked()
        it = self.make(f"select i1 {tag}, ptr {self.array}, ptr {self.make(f'getelementptr inbounds i32, ptr {self.elements}, i64 {k}')}")

        def when(way, body):
            yes, end = self.label(), self.label()
            self.emit(f"br i1 {tag}, label %{yes if way else end}, label %{end if way else yes}")
            self.start(yes)
            body()
            self.jump(end)
            self.start(end)

        def add(v):
            v = self.make(f"sext i32 {v} to i64")
            self.emit(f"store i64 {self.make(f'add i64 {self.make(f'mul i64 {self.make(f'load i64, ptr {self.sum}, align 8')}, 31')}, {v}')}, ptr {self.sum}, align 8")

        def buffer():
            return self.make(f"load ptr, ptr {self.make(f'{VIEW} {self.array}, i32 0, i32 2')}, align 8")

        held = buffer()

        def element():
            data = held if rng.random() < .8 else buffer()
            add(self.make(f"load i32, ptr {self.make(f'getelementptr inbounds i32, ptr {data}, i64 {k}') if k or rng.random() < .5 else data}, align 4"))

        def field():
            at = self.make(f"{VIEW} {it}, i32 0, i32 {rng.randrange(2)}")
            if rng.random() < .6:
                add(self.make(f"load i32, ptr {at}, align 4"))
            else:
                self.emit(f"store i32 {rng.randint(0, 9)}, ptr {at}, align 4")

        def write():
            self.emit(f"store i32 {self.integer(32, 0)}, ptr {it}, align 4")

        steps = [lambda: when(True, field), element, lambda: when(False, write), element, lambda: when(False, lambda: add(self.make(f"load i32, ptr {it}, align 4")))]
        if rng.random() < .3:
            rng.shuffle(steps)
        for one in steps:
            one()

    def short(self):
        """Turns that look at an object or at a short one: behind the short one there is no memory to read."""
        rng, tag, turns = self.rng, self.asked(), self.own_slot("i32")
        head, little, large, back, end = (self.label() for _ in range(5))
        it = self.make(f"select i1 {tag}, ptr {self.make('call ptr () @edge()')}, ptr {rng.choice(self.objects)}")
        self.emit(f"store i32 0, ptr {turns}, align 4")
        self.jump(head)
        self.start(head)
        first, out = rng.random() < .5, end if rng.random() < .6 else back
        self.emit(f"br i1 {tag}, label %{little}, label %{large}" if first else f"br i1 {self.make(f'xor i1 {tag}, true')}, label %{large}, label %{little}")

        def small():
            self.start(little)
            for _ in range(rng.randint(1, 2)):
                at = self.make(f"getelementptr inbounds %Short, ptr {it}, i32 0, i32 {rng.randrange(2)}")
                if rng.random() < .75:
                    v = self.make(f"sext i32 {self.make(f'load i32, ptr {at}, align 4')} to i64")
                    self.emit(f"store i64 {self.make(f'add i64 {self.make(f'load i64, ptr {self.sum}, align 8')}, {v}')}, ptr {self.sum}, align 8")
                else:
                    self.emit(f"store i32 {rng.randint(0, 9)}, ptr {at}, align 4")
            self.jump(out)

        def big():
            self.start(large)
            for _ in range(rng.randint(1, 4)):
                (self.take if rng.random() < .8 else self.give)(it)
            self.jump(back)

        for part in (small, big) if rng.random() < .5 else (big, small):
            part()
        self.start(back)
        now = self.make(f"add nsw i32 {self.make(f'load i32, ptr {turns}, align 4')}, 1")
        self.emit(f"store i32 {now}, ptr {turns}, align 4")
        self.emit(f"br i1 {self.make(f'icmp slt i32 {now}, {rng.randint(1, 5)}')}, label %{head}, label %{end}")
        self.start(end)

    def far(self):
        """An access so far off that its distance goes round, on a way no run takes and no rule sees through."""
        rng, yes, end = self.rng, self.label(), self.label()
        self.emit(f"br i1 {self.make(f'icmp eq ptr {self.make('call ptr () @edge()')}, null')}, label %{yes}, label %{end}")
        self.start(yes)
        at, kind = self.holder(), rng.choice(["i32", "i64", CELL])
        for _ in range(rng.randint(1, 3)):
            by = rng.choice([1 << 60, 1 << 61, 384307168202282325, 9223372036854775807, -9223372036854775808, -(1 << 60) - 1]) + rng.randrange(3)
            at = self.make(f"getelementptr inbounds {kind}, ptr {at}, i64 {min(by, 9223372036854775807)}")
        if rng.random() < .5:
            self.emit(f"store i32 {rng.randint(0, 9)}, ptr {at}, align 4")
        else:
            v = self.make(f"sext i32 {self.make(f'load i32, ptr {at}, align 4')} to i64")
            self.emit(f"store i64 {v}, ptr {self.sum}, align 8")
        self.jump(end)
        self.start(end)

    def disturb(self):
        """The block written by something that names no field."""
        rng, roll = self.rng, self.rng.random()
        if roll < .4:
            self.emit(f"call void (ptr, i64) @poke(ptr %m, i64 {self.make(f'load i64, ptr {self.sum}, align 8')})")
        elif roll < .7:
            n = rng.choice(code.INTS)
            self.emit(f"store i{n} {self.integer(n, 1)}, ptr {self.address(n)}, align 1")
        elif roll < .85:
            to = rng.choice(self.objects)
            self.emit(f"intrinsic llvm.memset.p0.i64(ptr {to}, i8 {rng.choice([0, 1, 255])}, i64 {rng.choice([4, 8, 40])}, i1 false)")
        else:
            holder = rng.choice(self.objects)
            self.emit(f"store i64 {self.integer(64, 0)}, ptr {self.make(f'getelementptr inbounds i8, ptr {holder}, i64 {rng.randrange(0, 33)}')}, align 1")

    def step(self, depth):
        rng, roll = self.rng, self.rng.random()
        if roll < .38:
            self.take()
        elif roll < .68:
            self.give()
        elif roll < .72:
            self.disturb()
        elif roll < .76:
            self.outside()
        elif roll < .78:
            self.atomic()
        elif roll < .81:
            self.guise()
        elif roll < .825 and depth < 3:
            self.short()
        elif roll < .832:
            self.far()
        elif roll < .9 or depth >= 3:
            self.test(depth)
        elif rng.random() < .4:
            self.few(depth)
        else:
            self.walk(depth)

    def steps(self, depth, most=5):
        for _ in range(self.rng.randint(1, most)):
            self.step(depth)

    def asked(self):
        k = self.rng.choice([0, 1, 2, 3, 5, 6, 7])
        kind = FIELDS[k][0]
        v = self.got(self.holder(), k)
        other = self.got(self.holder(), self.rng.choice([j for j, one in enumerate(FIELDS) if one[0] == kind])) if self.rng.random() < .4 else self.rng.choice([0, 1, 3, 77])
        return self.make(f"icmp {self.rng.choice(ORDERS)} {kind} {v}, {other}")

    def test(self, depth):
        yes, no, end, rng = self.label(), self.label(), self.label(), self.rng
        both, cond = rng.random() < .5, self.asked()
        if rng.random() < .3:
            cond = self.make(f"intrinsic llvm.expect.i1(i1 {cond}, i1 false)")
        self.emit(f"br i1 {cond}, label %{yes}, label %{no if both else end}")
        self.start(yes)
        self.steps(depth + 1, 3)
        if rng.random() < .12:
            self.emit(f"ret i64 {self.make(f'load i64, ptr {self.sum}, align 8')}")
        else:
            self.jump(rng.choice(self.ends) if self.ends and rng.random() < .15 else self.backs[-1] if self.backs and self.backs[-1] and rng.random() < .2 else end)
        if both:
            self.start(no)
            self.steps(depth + 1, 3)
            self.jump(end)
        self.start(end)

    def walk(self, depth):
        """A loop that a field holds the counter or the bound of, or neither, and that a number of turns ends in any case."""
        rng = self.rng
        turns, head, body, end, back = self.own_slot("i32"), self.label(), self.label(), self.label(), self.label()
        self.emit(f"store i32 0, ptr {turns}, align 4")
        near, anew, handed = self.near, rng.random() < .25, rng.random() < .25
        if handed:
            self.places.append(f"%at{len(self.places)}")
            at = self.places[-1]
            self.emit(f"store ptr {rng.choice(self.objects)}, ptr {at}, align 8")
        if rng.random() < .3:
            self.take()
        self.jump(head)
        self.start(head)
        if handed:
            self.near = [self.make(f"load ptr, ptr {at}, align 8")]
        now = self.make(f"load i32, ptr {turns}, align 4")
        cond = self.make(f"icmp slt i32 {now}, {rng.randint(1, [12, 5, 3][min(depth, 2)])}")
        if rng.random() < .6:
            k = rng.choice([0, 1, 7])
            holder = self.holder()
            more = self.make(f"icmp {rng.choice(['slt', 'ult', 'ne'])} i32 {self.got(holder, k)}, {self.got(holder, rng.choice([0, 1, 7]))}")
            cond = self.make(f"and i1 {cond}, {more}")
        self.emit(f"br i1 {cond}, label %{body}, label %{end}")
        self.start(body)
        inner = None
        if anew:
            inner = self.make(f"select i1 {self.make(f'icmp eq i32 {self.make(f'and i32 {now}, 1')}, 0')}, ptr {rng.choice(self.objects)}, ptr {rng.choice(self.objects)}")
            self.near = [inner]
        elif rng.random() < .2:
            self.near = [self.through(rng.choice(self.objects))]
        self.ends.append(end)
        on = self.label()
        self.backs.append(on)
        self.steps(depth + 1, 6)
        self.backs.pop()
        self.ends.pop()
        self.jump(on)
        self.start(on)
        if handed:
            self.emit(f"store ptr {self.make(f'select i1 {self.asked()}, ptr {rng.choice(self.objects)}, ptr {rng.choice(self.near)}')}, ptr {at}, align 8")
        self.emit(f"store i32 {self.make(f'add nsw i32 {self.make(f'load i32, ptr {turns}, align 4')}, 1')}, ptr {turns}, align 4")
        self.jump(back)
        self.start(back)
        self.jump(head)
        self.start(end)
        self.near = near
        if rng.random() < .5:
            self.take()

    def few(self, depth):
        """A loop whose turns its own numbers count, up or down, by one or more, with a checked step or not; the counter goes into an index
        and a remainder."""
        rng = self.rng
        n, by = rng.choice([32, 32, 64, 8]), rng.choice([1, 1, 1, 2, 5, -1, -3])
        turns = rng.randint(0, 7)
        first = rng.randint(-3, 9)
        last = first + by * turns
        order = rng.choice(["slt", "ne"] if by > 0 else ["sgt", "ne"])
        if order != "ne" and by not in (1, -1):
            last -= rng.randrange(abs(by)) * (1 if by > 0 else -1) if turns else 0
        i, head, body, end = self.own_slot(f"i{n}"), self.label(), self.label(), self.label()
        self.emit(f"store i{n} {first}, ptr {i}, align {n // 8}")
        self.jump(head)
        self.start(head)
        now = self.make(f"load i{n}, ptr {i}, align {n // 8}")
        self.emit(f"br i1 {self.make(f'icmp {order} i{n} {now}, {last}')}, label %{body}, label %{end}")
        self.start(body)
        left = self.make(f"{rng.choice(['srem', 'urem', 'and'])} i{n} {self.make(f'add i{n} {now}, {rng.randint(0, 5)}')}, {rng.choice([3, 5, 7])}")
        at = self.make(f"and i64 {left if n == 64 else self.make(f'sext i{n} {left} to i64')}, 63")
        place = self.make(f"getelementptr inbounds i32, ptr %m, i64 {at}")
        old = self.make(f"load i32, ptr {place}, align 1")
        self.emit(f"store i32 {self.make(f'{rng.choice(['add', 'xor'])} i32 {old}, {self.integer(32, 0)}')}, ptr {place}, align 1")
        self.ends.append(end)
        self.backs.append(None)  # a counter that the body steps over would never end
        if rng.random() < .7:
            self.steps(3, 2)
        if depth < 2 and rng.random() < .25:
            self.next(now if n == 32 else "3")
        self.backs.pop()
        self.ends.pop()
        if rng.random() < .5 and n > 8:
            pair = self.make(f"intrinsic llvm.sadd.with.overflow.i{n}(i{n} {now}, i{n} {by})")
            v, over = self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 0"), self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1")
            bad, fine = self.label(), self.label()
            self.emit(f"br i1 {over}, label %{bad}, label %{fine}")
            self.start(bad)
            self.emit("ret i64 -21")
            self.start(fine)
        else:
            v = self.make(f"add nsw i{n} {now}, {by}")
        self.emit(f"store i{n} {v}, ptr {i}, align {n // 8}")
        self.jump(head)
        self.start(end)
        if rng.random() < .5:  # the counter is read behind the loop
            self.emit(f"store i{n} {self.make(f'load i{n}, ptr {i}, align {n // 8}')}, ptr {self.slot(f'i{n}')}, align {n // 8}")

    def next(self, most):
        """A loop that goes back from two places, inside one whose turns are few."""
        rng = self.rng
        k, head, body, on, end = self.own_slot("i32"), self.label(), self.label(), self.label(), self.label()
        self.emit(f"store i32 0, ptr {k}, align 4")
        self.jump(head)
        self.start(head)
        now = self.make(f"load i32, ptr {k}, align 4")
        self.emit(f"br i1 {self.make(f'icmp slt i32 {now}, {rng.randint(1, 5)}')}, label %{body}, label %{end}")
        self.start(body)
        self.emit(f"store i32 {self.make(f'add nsw i32 {now}, 1')}, ptr {k}, align 4")
        self.emit(f"br i1 {self.make(f'icmp {rng.choice(ORDERS)} i32 {self.got(self.holder(), rng.choice([0, 1, 7]))}, {most}')}, label %{head}, label %{on}")
        self.start(on)
        self.take()
        self.jump(head)
        self.start(end)

    def fields(self):
        rng = self.rng
        if not self.objects:
            self.sum = self.own_slot("i64")
            self.emit(f"store i64 0, ptr {self.sum}, align 8")
            for _ in range(rng.randint(1, 3)):
                self.objects.append(self.object())
            self.array = self.own_slot('%"Array(Int32)"')
            self.elements = self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 60) * 8}")
            for k, v in enumerate((3, 4)):
                self.emit(f"store i32 {v}, ptr {self.make(f'{VIEW} {self.array}, i32 0, i32 {k}')}, align 4")
            self.emit(f"store ptr {self.elements}, ptr {self.make(f'{VIEW} {self.array}, i32 0, i32 2')}, align 8")
            self.emit(f"call void (ptr) @hold(ptr {rng.choice([one for one in self.objects if '%own' not in one] or ['%m'])})")
        self.liked = rng.sample(range(len(FIELDS)), rng.randint(1, 4))
        self.near = [rng.choice(self.objects)]
        for _ in range(rng.randint(1, 3)):
            rng.choice([self.walk, self.walk, self.few, self.test])(0)
        slot = self.slot("i64")
        self.emit(f"store i64 {self.make(f'add i64 {self.make(f'load i64, ptr {slot}, align 8')}, {self.make(f'load i64, ptr {self.sum}, align 8')}')}, ptr {slot}, align 8")

    def build(self):
        self.objects, self.near, self.ends, self.places, self.backs, self.framed = [], [], [], [], [], False
        super().build()

    def statement(self, depth):
        # Behind a jump of the graph an object of one of its blocks is not known in another.
        if depth > 0 or self.rng.random() < .3:
            super().statement(depth)
            return
        self.budget -= 5
        self.fields()

    def graph(self):
        pass

    def text(self):
        self.allocas += [(name, "ptr") for name in self.places]
        return super().text()


def module(first, last):
    leaves, parts = [], []
    for seed in range(first, last):
        made = FieldFunction(seed, leaves[-6:])
        if not made.calls:
            leaves.append(seed)
        parts.append(made.text())
    return HEADER + "\n" + "\n".join(parts)


OUTSIDE = code.OUTSIDE + [(name, 0) for name in ("edge", "hold", "other", "touch")]
for_target = code.for_target


def sources():
    made = code.sources()
    made["helpers"] = made["helpers"].replace("void ABI poke(", """#ifdef __wasm__
static uint8_t *last_page(void) { return (uint8_t *)(__builtin_wasm_memory_size(0) * 65536 - 65536); }
#define PAGE 65536
#else
#include <sys/mman.h>
#define PAGE 65536
static uint8_t *last_page(void) {
  static uint8_t *at;
  if (!at) { at = mmap(0, 2 * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0); mprotect(at + PAGE, PAGE, PROT_NONE); }
  return at;
}
#endif
uint8_t *ABI edge(void) { uint8_t *at = last_page() + PAGE - 8; memcpy(at, "\\7\\0\\0\\0\\5\\0\\0\\0", 8); LEVEL; SPOIL; return at; }
static uint8_t *held;
void ABI hold(uint8_t *object) { held = object; LEVEL; SPOIL; }
void ABI touch(uint8_t *object, int64_t v) { uint32_t word; memcpy(&word, object + (v & 7) * 4, 4); word += (uint32_t)(v >> 3 & 3) + 1; memcpy(object + (v & 7) * 4, &word, 4); LEVEL; SPOIL; }
void ABI other(int64_t v) { uint32_t word; memcpy(&word, held + (v >> 1 & 7) * 4, 4); word ^= (uint32_t)v | 1; memcpy(held + (v >> 1 & 7) * 4, &word, 4); LEVEL; SPOIL; }
void ABI poke(""", 1)
    return made
