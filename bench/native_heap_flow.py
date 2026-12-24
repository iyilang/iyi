#!/usr/bin/env python3
"""native_heap_flow.py: the functions and the runtime that native_code_flow.py --kind heap checks.

Random functions that allocate. Each is a function of native_code_flow.py that also holds objects in its variables: it makes
them with __iyi_new, reads and writes their fields, links them, copies them, stores them where others see them, gives them to
functions the inliner may or may not take, and compares them. Every store of a reference has the collector's barrier around it,
in the shape the lowering writes. The optimizer may put an object in the frame (escape), drop or join barriers (barrier), split
an object into registers (sroa) and share frame slots (stack-share); what is checked is that nobody can tell.

The runtime beside them is small and hostile:
- its collector runs at any call. It scans the stacks a word at a time and the callee-saved registers, and an object it does not
  reach is filled with 0xdd and handed out again. An object the frame lost sight of too early, or a pointer kept in a register
  the collector is not told of, is a wrong answer;
- a mark may begin at one call and end at a later one. It takes what the globals reach first and the stacks last, so a
  reference stored into an object already scanned is lost unless the barrier shaded it. A call between the two halves of a
  barrier ends the program;
- three fibers run the same function over the same objects and blocks, one after another at every yield, each on a stack of its
  own, and every yield moves the fiber to the other of two threads. A reference kept by one is read by another after the
  function that made it has returned and its frame was written over; a thread-local's address kept over a yield is the other
  thread's;
- the callee-saved registers hold known values when a function starts and are compared when it returns.

At the end everything the globals reach is hashed by its shape, never by an address.
"""
import re

import native_code_flow as code

TLS = "@tv = thread_local(localexec) global i64 0, align 8\n"
ACCESSORS = """define internal ptr @tv_at() noinline {
entry:
  %p = threadlocaladdr ptr @tv
  ret ptr %p
}
define internal i64 @tv_get() noinline {
entry:
  %p = threadlocaladdr ptr @tv
  %v = load i64, ptr %p, align 8
  ret i64 %v
}
define internal void @tv_add(i64 %n) noinline {
entry:
  %p = threadlocaladdr ptr @tv
  %v = load i64, ptr %p, align 8
  %w = add i64 %v, %n
  store i64 %w, ptr %p, align 8
  ret void
}
"""
HEADER = code.HEADER + """%A = type { i64, ptr, ptr, i32, i32, double }
%B = type { ptr, i64 }
%C = type { i64, i64, i32 }
%D = type { i64, [6 x ptr], i16 }
%E = type { ptr, i64, ptr }
%F = type { [40 x i64], ptr, i32 }
@__iyi_marking = external global i8
@roots = external global [20 x ptr]
""" + TLS + """declare external ptr @__iyi_new(i64, i64, i64)
declare external void @rt_begin()
declare external void @rt_shade(ptr, i64)
declare external void @keep(ptr, i64)
declare external ptr @given(i64)
declare external void @touch(ptr, i64, i64)
declare external void @yield()
define internal void @__iyi_write_barrier_begin() noinline {
entry:
  call void () @rt_begin()
  ret void
}
define internal void @__iyi_write_barrier(ptr %at, i64 %words) noinline {
entry:
  call void (ptr, i64) @rt_shade(ptr %at, i64 %words)
  ret void
}
""" + ACCESSORS


class Shape:
    """A type of objects: what the IR calls it, its size, its flags, its fields as (index path, offset, type)."""

    def __init__(self, number, name, size, flags, scalars, references):
        self.number, self.name, self.size, self.flags, self.scalars, self.references = number, name, size, flags, scalars, references

    @property
    def headed(self):
        return self.flags & 1


SHAPES = {
    "A": Shape(1, "A", 40, 1, [("0", 0, "i64"), ("3", 24, "i32"), ("4", 28, "i32"), ("5", 32, "double")], [("1", 8, "A"), ("2", 16, "B")]),
    "B": Shape(2, "B", 16, 1, [("1", 8, "i64")], [("0", 0, "C")]),
    "C": Shape(3, "C", 24, 3, [("0", 0, "i64"), ("1", 8, "i64"), ("2", 16, "i32")], []),
    "D": Shape(4, "D", 64, 1, [("0", 0, "i64"), ("2", 56, "i16")], [(f"1, i32 {k}", 8 + 8 * k, "A") for k in range(6)]),
    "E": Shape(5, "E", 24, 0, [("1", 8, "i64")], [("0", 0, "A"), ("2", 16, "E")]),
    "F": Shape(6, "F", 336, 1, [(f"0, i32 {k}", 8 * k, "i64") for k in (0, 1, 17, 39)] + [("2", 328, "i32")], [("1", 320, "B")]),
}
NAMES = list(SHAPES)
ROOTS = 20
OFFSET = 'call i64 (ptr) asm "movq $$${1:P}@TPOFF, $0", "=r,s"(ptr @tv)'


def new_text(shape, literal=False):
    size = str(shape.size) if literal else f"ptrtoint (ptr getelementptr (%{shape.name}, ptr null, i32 1) to i64)"
    return f"call ptr (i64, i64, i64) @__iyi_new(i64 {size}, i64 {shape.number}, i64 {shape.flags})"


def helpers_text():
    """For every shape, what a class has in the lowering's output: `new`, which allocates, runs `initialize` and returns the
    object, and a setter of its first reference."""
    def bracket(at, store, end):
        return f"""  %m{end} = load i8, ptr @__iyi_marking, align 1
  %c{end} = icmp ne i8 %m{end}, 0
  br i1 %c{end}, label %b{end}, label %p{end}
b{end}:
  call void () @__iyi_write_barrier_begin()
  br label %j{end}
p{end}:
  br label %j{end}
j{end}:
  {store}
  br i1 %c{end}, label %s{end}, label %e{end}
s{end}:
  call void (ptr, i64) @__iyi_write_barrier(ptr {at}, i64 1)
  br label %e{end}
e{end}:
"""
    parts = []
    for s in SHAPES.values():
        path, _, of = s.scalars[0]
        body = f"  %f = getelementptr inbounds %{s.name}, ptr %o, i32 0, i32 {path}\n  store {of} %v, ptr %f, align 8\n"
        for k, (at, _, _) in enumerate(s.references[:2]):
            body += f"  %r{k} = getelementptr inbounds %{s.name}, ptr %o, i32 0, i32 {at}\n" + bracket(f"%r{k}", f"store ptr %x{k}, ptr %r{k}, align 8", k)
        parts.append(f"define internal iyicc void @{s.name}_initialize(ptr %o, i64 %v, ptr %x0, ptr %x1) {{\nentry:\n{body}  ret void\n}}\n")
        parts.append(f"define internal iyicc ptr @{s.name}_new(i64 %v, ptr %x0, ptr %x1) {{\nentry:\n  %o = {new_text(s)}\n"
                     f"  call iyicc void (ptr, i64, ptr, ptr) @{s.name}_initialize(ptr %o, i64 %v, ptr %x0, ptr %x1)\n  ret ptr %o\n}}\n")
        if s.references:
            parts.append(f"define internal iyicc ptr @{s.name}_set(ptr %o, ptr %x) {{\nentry:\n  %r = getelementptr inbounds %{s.name}, ptr %o, i32 0, i32 {s.references[0][0]}\n"
                         + bracket("%r", "store ptr %x, ptr %r, align 8", 0) + "  ret ptr %x\n}\n")
    return "".join(parts)


class HeapFunction(code.Function):
    """A function over scalars and objects. helper: it is internal and takes an object, for the functions of its module to call."""

    def __init__(self, seed, callees, helpers=(), helper=None):
        self.objects, self.helpers, self.helper, self.quiet = [], helpers, helper, 0
        super().__init__(seed, callees)

    def tiny(self):
        self.build()

    # Objects

    def object_slot(self, kind=None):
        if kind is None:
            return self.rng.choice(self.objects)
        return self.rng.choice([o for o in self.objects if o[1] == kind])

    def object(self, kind):
        """A reference to an object of a kind: the one in a variable, and now and then one of two."""
        v = self.make(f"load ptr, ptr {self.object_slot(kind)[0]}, align 8")
        if self.rng.random() < .1:
            v = self.make(f"select i1 {self.truth()}, ptr {v}, ptr {self.make(f'load ptr, ptr {self.object_slot(kind)[0]}, align 8')}")
        return v

    def field(self, kind, pointer, path):
        return self.make(f"getelementptr inbounds %{kind}, ptr {pointer}, i32 0, i32 {path}")

    def bracket(self, at, words, body):
        """The barrier's two halves around what body writes, as the lowering writes them."""
        begin, plain, join, shade, done = [self.label() for _ in range(5)]
        active = self.make(f"icmp ne i8 {self.make('load i8, ptr @__iyi_marking, align 1')}, 0")
        self.emit(f"br i1 {active}, label %{begin}, label %{plain}")
        self.start(begin)
        self.emit("call void () @__iyi_write_barrier_begin()")
        self.jump(join)
        self.start(plain)
        self.jump(join)
        self.start(join)
        body()
        self.emit(f"br i1 {active}, label %{shade}, label %{done}")
        self.start(shade)
        self.emit(f"call void (ptr, i64) @__iyi_write_barrier(ptr {at}, i64 {words})")
        self.jump(done)
        self.start(done)

    def clear_object(self, kind):
        """An object's memory filled with zeros, under one barrier."""
        v, size = self.object(kind), SHAPES[kind].size
        self.bracket(v, size // 8, lambda: self.emit(f"intrinsic llvm.memset.p0.i64(ptr {v}, i8 0, i64 {size}, i1 false)"))

    def put_reference(self, at, value):
        self.bracket(at, 1, lambda: self.emit(f"store ptr {value}, ptr {at}, align 8"))

    def put_scalar(self, kind, pointer, field, value=None):
        path, _, of = field
        if value is None:
            value = self.double(1) if of == "double" else self.integer(int(of[1:]), 1)
        self.emit(f"store {of} {value}, ptr {self.field(kind, pointer, path)}, align {code.bits(of) // 8}")

    def take_scalar(self, kind, pointer, field):
        """A scalar field, added into a variable of its type."""
        path, _, of = field
        v = self.make(f"load {of}, ptr {self.field(kind, pointer, path)}, align {code.bits(of) // 8}")
        slot, size = self.slot(of), code.bits(of) // 8
        if of == "double":
            v = self.bounded(self.make(f"fadd double {v}, {self.make(f'load double, ptr {slot}, align 8')}"))
        else:
            v = self.make(f"{self.rng.choice(['add', 'xor', 'sub'])} {of} {self.make(f'load {of}, ptr {slot}, align {size}')}, {v}")
        self.emit(f"store {of} {v}, ptr {slot}, align {size}")

    def fresh_object(self, kind):
        """A new object, its fields written as an initializer writes them, or left zero."""
        shape, rng = SHAPES[kind], self.rng
        if rng.random() < .4:  # through its `new`
            given = [self.object(of) if rng.random() < .7 else "null" for _, _, of in shape.references[:2]] + ["null", "null"]
            return self.make(f"call iyicc ptr (i64, ptr, ptr) @{kind}_new(i64 {self.integer(64, 1)}, ptr {given[0]}, ptr {given[1]})")
        v = self.make(new_text(shape, rng.random() < .25))
        for field in shape.scalars:
            if rng.random() < .6:
                self.put_scalar(kind, v, field)
        for path, _, of in shape.references:
            roll = rng.random()
            if roll < .4:
                self.put_reference(self.field(kind, v, path), self.object(of))
            elif roll < .5:
                self.put_reference(self.field(kind, v, path), "null")
            elif roll < .56 and self.budget > 0:
                self.budget -= 1
                self.put_reference(self.field(kind, v, path), self.fresh_object(of))
        return v

    def with_reference(self, kind, pointer, then):
        """then(reference, type) where a reference field is not null."""
        path, _, of = self.rng.choice(SHAPES[kind].references)
        v = self.make(f"load ptr, ptr {self.field(kind, pointer, path)}, align 8")
        yes, end = self.label(), self.label()
        self.emit(f"br i1 {self.make(f'icmp {self.rng.choice(['ne', 'ne'])} ptr {v}, null')}, label %{yes}, label %{end}")
        self.start(yes)
        then(v, of)
        self.jump(end)
        self.start(end)

    def root(self, kind):
        k = self.rng.choice([k for k in range(ROOTS) if NAMES[k % len(NAMES)] == kind])
        return self.make(f"getelementptr inbounds [{ROOTS} x ptr], ptr @roots, i64 0, i64 {k}")

    def set_object(self, value, kind):
        self.emit(f"store ptr {value}, ptr {self.object_slot(kind)[0]}, align 8")

    def object_statement(self, depth):
        rng, roll = self.rng, self.rng.random()
        kind = self.object_slot()[1]
        shape = SHAPES[kind]
        if roll < .16:
            v = self.fresh_object(kind)
            if rng.random() < .55:
                self.set_object(v, kind)
            else:
                self.use(v, kind)
        elif roll < .34:
            v = self.object(kind)
            for _ in range(rng.randint(1, 3)):
                (self.put_scalar if rng.random() < .5 else self.take_scalar)(kind, v, rng.choice(shape.scalars))
        elif roll < .46 and shape.references:
            v = self.object(kind)
            if rng.random() < .15:
                self.make(f"call iyicc ptr (ptr, ptr) @{kind}_set(ptr {v}, ptr {self.object(shape.references[0][2])})")
            for path, _, of in rng.sample(shape.references, min(len(shape.references), rng.randint(1, 3))):
                self.put_reference(self.field(kind, v, path), "null" if rng.random() < .15 else self.object(of))
        elif roll < .56 and shape.references:
            self.with_reference(kind, self.object(kind), lambda v, of: self.set_object(v, of) if rng.random() < .6 else self.use(v, of))
        elif roll < .62:
            self.put_reference(self.root(kind), self.object(kind))
        elif roll < .67:
            self.set_object(self.make(f"load ptr, ptr {self.root(kind)}, align 8"), kind)
        elif roll < .72:
            rng.choice([self.copy_object, self.copy_object, self.local_copy, self.local_copy, self.clear_object])(kind)
        elif roll < .77:
            other = "null" if rng.random() < .3 else self.object(kind)
            self.emit(f"store i1 {self.make(f'icmp {rng.choice(['eq', 'ne'])} ptr {self.object(kind)}, {other}')}, ptr {rng.choice(self.flags)}, align 1")
        elif roll < .80 and shape.headed:
            v = self.make(f"load i32, ptr {self.make(f'getelementptr i8, ptr {self.object(kind)}, i64 -4')}, align 4")
            self.emit(f"store i32 {v}, ptr {self.slot('i32')}, align 4")
        elif roll < .90:
            self.call_object(kind)
        elif roll < .95:
            self.emit("call void () @yield()")
        elif rng.random() < .5:
            self.thread_local()
        elif rng.random() < .5:
            self.emit(f"call void (i64) @tv_add(i64 {self.integer(64, 0)})")
        else:
            v = self.make("call i64 () @tv_get()")
            self.emit(f"store i64 {v}, ptr {self.slot('i64')}, align 8")

    def thread_local(self):
        """A thread-local as x86_64 Linux code of iyi names it: its offset, an asm statement's, on the thread pointer, a volatile
        load; or through %fs with the offset alone. The address is not used past a yield: LLVM reads %fs anew where it folds it."""
        rng = self.rng
        offset = self.make(OFFSET)
        if rng.random() < .3:
            v = self.make(f"volatile load i64, ptr addrspace(257) {self.make(f'inttoptr i64 {offset} to ptr addrspace(257)')}, align 8")
        else:
            pointer = self.make("volatile load i64, ptr addrspace(257) null, align 8")
            at = self.make(f"inttoptr i64 {self.make(f'add i64 {pointer}, {offset}')} to ptr")
            v = self.make(f"load i64, ptr {at}, align 8")
            if rng.random() < .6:
                self.emit(f"store i64 {self.make(f'add i64 {v}, {self.integer(64, 0)}')}, ptr {at}, align 8")
        if rng.random() < .3:
            self.emit("call void () @yield()")
            v = self.make(f"add i64 {v}, {self.make('call i64 () @tv_get()')}")
        self.emit(f"store i64 {v}, ptr {self.slot('i64')}, align 8")

    def use(self, v, kind):
        """What a temporary object is for: its fields, once or twice."""
        for _ in range(self.rng.randint(1, 3)):
            if self.rng.random() < .3:
                self.put_scalar(kind, v, self.rng.choice(SHAPES[kind].scalars))
            self.take_scalar(kind, v, self.rng.choice(SHAPES[kind].scalars))

    def copy_object(self, kind):
        """A copy of one object over another, all of it or its first words, under one barrier."""
        shape = SHAPES[kind]
        source, dest = self.object(kind), self.fresh_object(kind) if self.rng.random() < .5 else self.object(kind)
        size = shape.size if self.rng.random() < .7 else 8 * self.rng.randint(1, shape.size // 8)
        self.bracket(dest, size // 8, lambda: self.emit(f"intrinsic llvm.memmove.p0.p0.i64(ptr {dest}, ptr {source}, i64 {size}, i1 false)"))
        if self.rng.random() < .5:
            self.set_object(dest, kind)
        else:
            self.use(dest, kind)

    def local_copy(self, kind):
        """An object's bytes in the frame, as a struct read out of it: read there after a call, and now and then written back."""
        shape, rng, v = SHAPES[kind], self.rng, self.object(kind)
        place = self.own_slot(f"[{shape.size // 8} x i64]")
        self.emit(f"intrinsic llvm.memmove.p0.p0.i64(ptr {place}, ptr {v}, i64 {shape.size}, i1 false)")
        roll = rng.random()
        if roll < .3:
            self.emit("call void () @yield()")
        elif roll < .5:
            self.set_object(self.fresh_object(kind), kind)
        if not shape.references:
            at = self.make(f"getelementptr inbounds i64, ptr {place}, i64 {self.make(f'urem i64 {self.integer(64, 0)}, {shape.size // 8}')}")
            if rng.random() < .3:
                self.emit(f"store i64 {self.integer(64, 1)}, ptr {at}, align 8")
            self.emit(f"store i64 {self.make(f'load i64, ptr {at}, align 8')}, ptr {self.slot('i64')}, align 8")
        elif rng.random() < .7:
            self.with_reference(kind, place, lambda v, of: self.set_object(v, of))
        if rng.random() < .4:
            to = self.object(kind)
            self.bracket(to, shape.size // 8, lambda: self.emit(f"intrinsic llvm.memmove.p0.p0.i64(ptr {to}, ptr {place}, i64 {shape.size}, i1 false)"))
        else:
            self.take_scalar(kind, place, rng.choice(shape.scalars))

    def call_object(self, kind):
        rng, number, roll = self.rng, SHAPES[kind].number, self.rng.random()
        mine = [h for h in self.helpers if h[1] == kind]
        if roll < .35 and mine and (not self.loops or rng.random() < .3):
            name = rng.choice(mine)[0]
            v = self.fresh_object(kind) if rng.random() < .5 else self.object(kind)
            r = self.make(f"call i64 (ptr, i64, ptr) @{name}(ptr {v}, i64 {self.integer(64, 1)}, ptr %m)")
            self.emit(f"store i64 {r}, ptr {self.slot('i64')}, align 8")
        elif roll < .55:
            self.emit(f"call void (ptr, i64) @keep(ptr {self.object(kind)}, i64 {number})")
        elif roll < .75:
            self.set_object(self.make(f"call ptr (i64) @given(i64 {number})"), kind)
        else:
            self.emit(f"call void (ptr, i64, i64) @touch(ptr {self.object(kind)}, i64 {number}, i64 {self.integer(64, 1)})")

    def statement(self, depth):
        self.first_objects()
        if self.rng.random() < .55 and self.budget > 0:
            self.budget -= 1
            self.object_statement(depth)
        else:
            super().statement(depth)

    def build(self):
        rng = self.rng
        if self.helper:
            self.budget = rng.choice([1, 2, 4, 8])
        kinds = rng.sample(NAMES, rng.randint(1, 3))
        if self.helper:
            kinds.append(self.helper[1])
        while True:  # a reference's type has a variable to go to
            more = {of for k in kinds for _, _, of in SHAPES[k].references} - set(kinds)
            if not more:
                break
            kinds += sorted(more)
        for kind in dict.fromkeys(kinds):
            for k in range(rng.randint(1, 2)):
                self.objects.append((f"%o{kind}.{k}", kind))
        super().build()

    def graph(self):
        self.first_objects()
        super().graph()

    def first_objects(self):
        """Every object variable holds an object before anything reads one."""
        if self.quiet:
            return
        self.quiet = 1
        for name, kind in self.objects:
            if self.helper and kind == self.helper[1]:
                v = "%o"
            else:
                v = self.make(f"load ptr, ptr {self.root(kind)}, align 8")
            self.emit(f"store ptr {v}, ptr {name}, align 8")
        for name, kind in self.objects:
            if self.rng.random() < .5:
                self.emit(f"store ptr {self.fresh_object(kind)}, ptr {name}, align 8")

    def finish(self):
        """What the variables hold at the end counts: some of it is seen by its fields, some is kept."""
        self.first_objects()
        for name, kind in self.objects:
            v = self.make(f"load ptr, ptr {name}, align 8")
            if self.rng.random() < .25:
                self.emit(f"call void (ptr, i64) @keep(ptr {v}, i64 {SHAPES[kind].number})")
            for field in SHAPES[kind].scalars:
                if self.rng.random() < .5:
                    self.take_scalar(kind, v, field)

    def text(self):
        frame = [f"  {name} = alloca ptr, align 8" for name, _ in self.objects]
        text = super().text()
        if self.helper:
            how = " noinline" if self.rng.random() < .35 else ""
            head = f"define internal i64 @{self.helper[0]}(ptr %o, i64 %a, ptr %m){how} {{\nentry:\n"
            head += "  %b = xor i64 %a, 77\n  %c = trunc i64 %a to i32\n  %d = and i32 %c, 7\n  %g = sitofp i32 %d to double\n"
            text = head + text.split("entry:\n", 1)[1]
        return text.replace("entry:\n", "entry:\n" + "\n".join(frame) + "\n", 1)


def module(first, last):
    leaves, parts = [], []
    for seed in range(first, last):
        helpers = []
        for k in range(seed % 3):
            made = HeapFunction(seed * 10 + k + 1000003, [], tuple(helpers), (f"h{seed}_{k}", NAMES[(seed * 7 + k * 5) % len(NAMES)]))
            parts.append(made.text())
            helpers.append(made.helper)
        made = HeapFunction(seed, leaves[-6:], tuple(helpers))
        if not made.calls:
            leaves.append(seed)
        parts.append(made.text())
    return HEADER + helpers_text() + "\n" + "\n".join(parts)


OUTSIDE = code.OUTSIDE + [(name, 0) for name in ("__iyi_new", "rt_begin", "rt_shade", "keep", "given", "touch", "yield", "tv_get", "tv_add", "tv_at")] + [("__iyi_marking", 1), ("roots", 1)]


def for_target(text, target):
    if target != "linux":  # the address comes from a function there, and Windows' accessors are the program's
        text = re.sub(r"(?m)^  (\S+) = volatile load i64, ptr addrspace\(257\) null, align 8$", r"  \1 = add i64 0, 0", text)
        text = re.sub(r"(?m)^  (\S+) = inttoptr i64 (\S+) to ptr addrspace\(257\)$", r"  \1 = inttoptr i64 \2 to ptr", text)
        text = text.replace("volatile load i64, ptr addrspace(257) ", "load i64, ptr ")
        text = re.sub(r"(?m)^  (\S+) = " + re.escape(OFFSET) + "$", r"  \1.p = call ptr () @tv_at()\n  \1 = ptrtoint ptr \1.p to i64", text)
    if target == "win64":
        text = text.replace(TLS, "").replace(ACCESSORS, "declare external i64 @tv_get()\ndeclare external void @tv_add(i64)\ndeclare external ptr @tv_at()\n")
    return code.for_target(text, target)


def layout_table():
    """The shapes as the runtime reads them: size, flags, the scalars' offsets and widths, the references' offsets and shapes."""
    rows = ["{0}"]
    for shape in SHAPES.values():
        scalars = ", ".join(f"{{{offset}, {code.bits(of) // 8}}}" for _, offset, of in shape.scalars)
        references = ", ".join(f"{{{offset}, {SHAPES[of].number}}}" for _, offset, of in shape.references) or "{0, 0}"
        rows.append(f"{{{shape.size}, {shape.flags}, {len(shape.scalars)}, {len(shape.references)}, {{{scalars}}}, {{{references}}}}}")
    return ",\n  ".join(rows)


RUNTIME = r"""
#include <pthread.h>
#ifdef __APPLE__
#include <dispatch/dispatch.h>
#define sem_t dispatch_semaphore_t
#define sem_init(s, shared, n) (*(s) = dispatch_semaphore_create(n))
#define sem_post(s) dispatch_semaphore_signal(*(s))
#define sem_wait(s) dispatch_semaphore_wait(*(s), DISPATCH_TIME_FOREVER)
#else
#include <semaphore.h>
#endif
#include <sys/mman.h>
typedef struct { int at, to; } field;
static struct { int size, flags, scalars, references; field scalar[6], reference[6]; } const shapes[] = {
  LAYOUTS };
enum { SHAPES = sizeof shapes / sizeof *shapes, ROOTS = 20, KEPT = 13, FIBERS = 3, STACK = 1 << 18, ARENA = 32 << 20, OBJECTS = 1 << 18 };
unsigned char __iyi_marking;
uint8_t *roots[ROOTS];
#ifdef WIN64ABI
/* The code's own way to a thread-local is through Windows' thread block, which Linux has not. */
static __thread int64_t tv;
int64_t ABI __attribute__((noinline)) tv_get(void) { return tv; }
void ABI __attribute__((noinline)) tv_add(int64_t n) { tv += n; }
int64_t *ABI __attribute__((noinline)) tv_at(void) { return &tv; }
#else
extern __thread int64_t tv;
#endif
static struct { uint8_t *p; int kind; } kept[KEPT];
static int kept_at;
void __attribute__((noreturn)) wrong(char const *what);

/* The heap: chunks of 16 bytes and more, each with an object; owner names a chunk's object by its place. */
static uint8_t arena[ARENA] __attribute__((aligned(4096)));
static uint32_t owner[ARENA / 16];
static struct { uint32_t at, chunk; uint8_t mark, live, atomic, headed; } objects[OBJECTS];
static uint32_t count, bump, next_free[OBJECTS], first_free[64], work[OBJECTS], waiting;
static uint64_t dice;
static int mode, in_bracket, quiet;
static uint64_t roll(void) { dice ^= dice << 13; dice ^= dice >> 7; dice ^= dice << 17; return dice; }

static void mark_word(uint64_t word) {
  uint64_t at = word - (uint64_t)arena;
  if (at >= ARENA || !owner[at / 16]) return;
  uint32_t o = owner[at / 16] - 1;
  if (!objects[o].live || objects[o].mark) return;
  objects[o].mark = 1; if (objects[o].headed) arena[objects[o].at] = 0x5b; work[waiting++] = o;
}
static void drain(void) {
  while (waiting) {
    uint32_t o = work[--waiting];
    if (!objects[o].atomic) for (uint32_t k = 0; k < objects[o].chunk; k += 8) { uint64_t v; memcpy(&v, arena + objects[o].at + k, 8); mark_word(v); }
  }
}
static void mark_words(void const *from, void const *to) {
  for (uint64_t const *p = from; p < (uint64_t const *)to; p++) mark_word(*p);
}

/* Fibers. switch_to keeps the callee-saved registers on the stack it leaves, where the collector finds them. */
static struct { uint8_t *low, *top, *sp; int done; int64_t result; } fiber[FIBERS];
static int running = -1, busy;
static uint8_t *home[2];
static sem_t wake[2], over;
static int on;
SWITCH

static void __attribute__((noinline)) collect_stacks(void) {
  uint64_t saved[24];
  SAVED(saved);
  for (int k = 0; k < FIBERS; k++)
    if (!fiber[k].done && fiber[k].sp) mark_words(k == running ? (uint8_t *)saved : fiber[k].sp, fiber[k].top);
}
static void mark_globals(void) {
  for (int k = 0; k < ROOTS; k++) mark_word((uint64_t)roots[k]);
  for (int k = 0; k < KEPT; k++) mark_word((uint64_t)kept[k].p);
  drain();
}
static void begin_mark(void) {
  for (uint32_t o = 0; o < count; o++) { objects[o].mark = 0; if (objects[o].live && objects[o].headed) arena[objects[o].at] = 0x11; }
  mark_globals();
}
static void end_mark(void) {
  mark_globals(); collect_stacks(); drain();
  for (uint32_t o = 0; o < count; o++) if (objects[o].live && !objects[o].mark) {
    memset(arena + objects[o].at, 0xdd, objects[o].chunk);
    objects[o].live = 0; next_free[o] = first_free[objects[o].chunk / 16]; first_free[objects[o].chunk / 16] = o + 1;
  }
  __iyi_marking = 0;
}
/* What the collector does at a call: nothing, all of a collection, or a part of one. */
static void step(void) {
  if (in_bracket) wrong("a call inside a barrier");
  if (quiet) return;
  uint64_t r = roll() >> 20;
  if (mode == 0) return;
  if (__iyi_marking) { if (r % 3 == 0) end_mark(); }
  else if (mode == 1 || (mode == 3 && r % 8 == 0)) { begin_mark(); end_mark(); }
  else if (r % 3 == 0) { begin_mark(); __iyi_marking = 1; }
}

static uint8_t *make(uint64_t size, uint64_t kind, uint64_t flags) {
  uint32_t head = flags & 1 ? 8 : 0, chunk = (size + head + 15) & ~15u, o;
  if (kind < 1 || kind >= SHAPES || size != (uint64_t)shapes[kind].size || flags != (uint64_t)shapes[kind].flags) wrong("an allocation of no shape");
  if (first_free[chunk / 16]) { o = first_free[chunk / 16] - 1; first_free[chunk / 16] = next_free[o]; }
  else {
    if (bump + chunk > ARENA || count == OBJECTS) raise(SIGVTALRM);
    o = count++; objects[o].at = bump; objects[o].chunk = chunk;
    for (uint32_t k = 0; k < chunk; k += 16) owner[(bump + k) / 16] = o + 1;
    bump += chunk;
  }
  uint8_t *p = arena + objects[o].at;
  memset(p, 0, chunk);
  objects[o].live = 1; objects[o].headed = head != 0; objects[o].atomic = flags >> 1 & 1; objects[o].mark = __iyi_marking != 0;
  if (head) { uint32_t word[2] = {0x77, kind}; memcpy(p, word, 8); }
  return p + head;
}
static void check_kind(uint8_t *p, int64_t kind) {
  uint64_t at = (uint64_t)p - (uint64_t)arena; uint32_t type;
  if (at >= ARENA || !owner[at / 16] || !objects[owner[at / 16] - 1].live) wrong("a reference to no object");
  if (shapes[kind].flags & 1) { memcpy(&type, p - 4, 4); if (type != kind) wrong("an object of another type"); }
}
/* The runtime's own store of a reference, with the barrier's work done. */
static void put(uint8_t **at, uint8_t *p) { *at = p; if (__iyi_marking) { mark_word((uint64_t)p); drain(); } }
static uint8_t *kept_one(int64_t kind) {
  for (int k = 1; k <= KEPT; k++) { int at = (kept_at + KEPT - k) % KEPT; if (kept[at].p && kept[at].kind == kind) return kept[at].p; }
  uint8_t *p = make(shapes[kind].size, kind, shapes[kind].flags);
  if (shapes[kind].scalars) p[shapes[kind].scalar[0].at] = 40 + kind;
  return p;
}

uint8_t *ABI __iyi_new(uint64_t size, uint64_t kind, uint64_t flags) { step(); uint8_t *p = make(size, kind, flags); SPOIL; return p; }
void ABI rt_begin(void) { step(); in_bracket = 1; SPOIL; }
void ABI rt_shade(uint8_t *at, uint64_t words) {
  if (!in_bracket) wrong("the end of a barrier without its beginning");
  in_bracket = 0;
  if (__iyi_marking) { for (uint64_t k = 0; k < words; k++) { uint64_t v; memcpy(&v, at + 8 * k, 8); mark_word(v); } drain(); }
  SPOIL;
}
void ABI keep(uint8_t *p, int64_t kind) { step(); check_kind(p, kind); put(&kept[kept_at].p, p); kept[kept_at].kind = kind; kept_at = (kept_at + 1) % KEPT; SPOIL; }
uint8_t *ABI given(int64_t kind) { step(); uint8_t *p = kept_one(kind); SPOIL; return p; }
void ABI touch(uint8_t *p, int64_t kind, int64_t v) {
  step(); check_kind(p, kind);
  field f = shapes[kind].scalar[(uint64_t)v % shapes[kind].scalars];
  if (f.to == 8 && kind == 1 && f.at == 32) { double d; memcpy(&d, p + f.at, 8); d = d * .5 + (v & 255); memcpy(p + f.at, &d, 8); }
  else p[f.at + (v >> 8 & 1)] ^= v >> 3;
  if (shapes[kind].references && v % 3 == 0) {
    field r = shapes[kind].reference[(uint64_t)v / 3 % shapes[kind].references];
    put((uint8_t **)(p + r.at), v % 5 ? kept_one(r.to) : 0);
  }
  SPOIL;
}
void ABI yield(void) {
  step();
  int thread = on, me = running;
  running = -1;
  switch_to(&fiber[me].sp, home[thread]);
  SPOIL;
}

/* What the globals reach, by its shape: an object met again is the number it was met as. */
static uint64_t seen_hash; static uint32_t met[OBJECTS], meetings;
static void see(uint64_t v) { seen_hash = (seen_hash ^ v) * 1099511628211u; }
static void visit(uint8_t *p, int kind) {
  static struct { uint8_t *p; int kind; } stack[OBJECTS];
  int n = 0;
  stack[n].p = p; stack[n++].kind = kind;
  while (n) {
    p = stack[--n].p; kind = stack[n].kind;
    if (!p) { see(7); continue; }
    check_kind(p, kind);
    uint32_t o = owner[(p - arena) / 16] - 1;
    if (met[o]) { see(met[o] + 11); continue; }
    met[o] = ++meetings; see(kind);
    for (int k = 0; k < shapes[kind].scalars; k++) { uint64_t v = 0; memcpy(&v, p + shapes[kind].scalar[k].at, shapes[kind].scalar[k].to); see(v); }
    for (int k = 0; k < shapes[kind].references; k++) { memcpy(&stack[n].p, p + shapes[kind].reference[k].at, 8); stack[n++].kind = shapes[kind].reference[k].to; if (n > OBJECTS - 16) wrong("too many objects"); }
  }
}
"""

MAIN = r"""
#ifdef WIN64ABI
typedef int64_t (*fn)(void);
extern fn table[];
extern char const object_path[];
void load_program(char const *path);
int64_t win64_checked(fn f, int64_t a, int64_t b, int32_t c, int32_t d, double g, uint8_t *m, void (*wrong)(char const *));
#define checked(...) win64_checked(__VA_ARGS__, wrong)
#else
typedef int64_t (*fn)(int64_t, int64_t, int32_t, int32_t, double, uint8_t *);
extern fn const table[];
#endif
extern int const count_of, first;
static int at, round_now; static void died(int s) { printf("%d signal %d\n", first + at, s); fflush(stdout); _exit(3); }
void wrong(char const *what) { printf("%d %s\n", first + at, what); fflush(stdout); _exit(3); }
static uint8_t block[1024] __attribute__((aligned(16)));
static struct { int64_t a, b; int32_t c, d; double g; } given_to[FIBERS];

#ifndef WIN64ABI
CHECKED
#endif

static void body(void) {
  int me = running;
  fiber[me].result = checked(table[at], given_to[me].a, given_to[me].b, given_to[me].c, given_to[me].d, given_to[me].g, block + 256);
  fiber[me].done = 1; running = -1;
  switch_to(&fiber[me].sp, home[on]);
  __builtin_trap();
}
static void *thread(void *which) {
  int me = (int)(intptr_t)which;
  static uint8_t signals[2][1 << 16];
  sigaltstack(&(stack_t){.ss_sp = signals[me], .ss_size = sizeof signals[me]}, 0);
  for (;;) {
    sem_wait(&wake[me]);
    int next = -1;
    for (int k = 1; k <= FIBERS; k++) if (!fiber[(busy + k) % FIBERS].done) { next = (busy + k) % FIBERS; break; }
    if (next < 0) { sem_post(&over); continue; }
    static __thread int round_seen;
    if (round_seen != round_now) { round_seen = round_now; tv = 0; }
    on = me; busy = running = next;
    switch_to(&home[me], fiber[next].sp);
    sem_post(&wake[1 - me]);
  }
  return 0;
}

int main(int argc, char **argv) {
  int only = argc > 1 ? atoi(argv[1]) - first : -1;
  struct sigaction act = {.sa_handler = died, .sa_flags = SA_ONSTACK};
  int signals[] = {SIGSEGV, SIGILL, SIGFPE, SIGVTALRM, SIGBUS, SIGTRAP, SIGABRT};
  for (int k = 0; k < 7; k++) sigaction(signals[k], &act, 0);
  pthread_t threads[2];
#ifdef WIN64ABI
  load_program(object_path);
#endif
  sem_init(&over, 0, 0);
  for (int k = 0; k < 2; k++) { sem_init(&wake[k], 0, 0); }
  for (int k = 0; k < FIBERS; k++) { fiber[k].low = mmap(0, STACK, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); fiber[k].top = fiber[k].low + STACK; mprotect(fiber[k].low, 4096, PROT_NONE); }
  for (int k = 0; k < 2; k++) { fiber[0].done = fiber[1].done = fiber[2].done = 1; pthread_create(&threads[k], 0, thread, (void *)(intptr_t)k); }
  for (at = 0; at < count_of; at++) {
    if (only >= 0 && only != at) continue;
    uint64_t h = 1469598103934665603u, x = 88172645463325252u + first + at;
    setitimer(ITIMER_VIRTUAL, &(struct itimerval){{0, 0}, {20, 0}}, 0);
    for (int turn = 0; turn < 8; turn++) {
#define NEXT (x ^= x << 13, x ^= x >> 7, x ^= x << 17)
      memset(owner, 0, (bump / 16 + 1) * sizeof *owner); memset(first_free, 0, sizeof first_free); memset(met, 0, count * sizeof *met);
      count = bump = waiting = meetings = 0; __iyi_marking = 0; in_bracket = 0; kept_at = 0; quiet = 1;
      memset(kept, 0, sizeof kept); dice = x | 1;
      for (int k = 0; k < 1024; k += 8) { uint64_t v = NEXT; if (turn & 1) v &= 0x0303030303030303u; memcpy(block + k, &v, 8); }
      for (int k = 0; k < ROOTS; k++) roots[k] = 0;
      for (int k = 0; k < ROOTS; k++) {
        int kind = k % (SHAPES - 1) + 1; uint8_t *p = make(shapes[kind].size, kind, shapes[kind].flags);
        for (int j = 0; j < shapes[kind].scalars; j++) { int64_t v = NEXT % 1000; double d = v; memcpy(p + shapes[kind].scalar[j].at, kind == 1 && j == 3 ? (void *)&d : &v, shapes[kind].scalar[j].to); }
        for (int j = 0; j < shapes[kind].references; j++) for (int i = 0; i < k; i++) if (i % (SHAPES - 1) + 1 == shapes[kind].reference[j].to && NEXT % 3) memcpy(p + shapes[kind].reference[j].at, &roots[i], 8);
        roots[k] = p;
      }
      for (int k = 0; k < FIBERS; k++) {
        given_to[k].a = NEXT; given_to[k].b = NEXT; given_to[k].c = NEXT; given_to[k].d = NEXT; given_to[k].g = (double)(int32_t)NEXT / 8;
        if (turn % 3 == 1) { given_to[k].a = given_to[k].a % 24 - 4; given_to[k].b %= 12; given_to[k].c %= 30; given_to[k].d = given_to[k].d % 9 - 2; given_to[k].g = given_to[k].d * 3; }
        memset(fiber[k].low + 4096, 0x33, STACK - 4096);
        fiber[k].done = 0; fiber[k].sp = first_frame(fiber[k].top);
      }
      round_now++; mode = turn % 4; quiet = 0; busy = FIBERS - 1;
      sem_post(&wake[turn & 1]); sem_wait(&over);
      quiet = 1; seen_hash = h;
      if (in_bracket) wrong("a barrier left open");
      for (int k = 0; k < FIBERS; k++) see(fiber[k].result);
      for (int k = 0; k < 1024; k += 8) { uint64_t v; memcpy(&v, block + k, 8); see(v); }
      for (int k = 0; k < ROOTS; k++) visit(roots[k], k % (SHAPES - 1) + 1);
      for (int k = 0; k < KEPT; k++) if (kept[k].p) visit(kept[k].p, kept[k].kind);
      if (getenv("TRACE")) printf("turn %d: %016llx; results %llx %llx %llx, %u objects\n", turn, (unsigned long long)seen_hash, (unsigned long long)fiber[0].result, (unsigned long long)fiber[1].result, (unsigned long long)fiber[2].result, meetings);
      h = seen_hash;
    }
    printf("%d %016llx\n", first + at, (unsigned long long)h);
  }
  return 0;
}
"""

SWITCH = r"""
void switch_to(uint8_t **from, uint8_t *to) __asm__("switch_to");
static void body(void);
#if defined(__aarch64__)
__asm__(".text\n.globl switch_to\n.p2align 2\nswitch_to:\n sub sp,sp,#160\n stp x19,x20,[sp]\n stp x21,x22,[sp,#16]\n stp x23,x24,[sp,#32]\n stp x25,x26,[sp,#48]\n stp x27,x28,[sp,#64]\n stp x29,x30,[sp,#80]\n"
        " stp d8,d9,[sp,#96]\n stp d10,d11,[sp,#112]\n stp d12,d13,[sp,#128]\n stp d14,d15,[sp,#144]\n mov x9,sp\n str x9,[x0]\n mov sp,x1\n"
        " ldp x19,x20,[sp]\n ldp x21,x22,[sp,#16]\n ldp x23,x24,[sp,#32]\n ldp x25,x26,[sp,#48]\n ldp x27,x28,[sp,#64]\n ldp x29,x30,[sp,#80]\n ldp d8,d9,[sp,#96]\n ldp d10,d11,[sp,#112]\n ldp d12,d13,[sp,#128]\n ldp d14,d15,[sp,#144]\n add sp,sp,#160\n ret\n");
#define SAVED(to) __asm__ volatile("stp x19,x20,[%0]; stp x21,x22,[%0,#16]; stp x23,x24,[%0,#32]; stp x25,x26,[%0,#48]; stp x27,x28,[%0,#64]; stp d8,d9,[%0,#80]; stp d10,d11,[%0,#96]; stp d12,d13,[%0,#112]; stp d14,d15,[%0,#128]" :: "r"(memset(to, 0, sizeof to)) : "memory")
static uint8_t *first_frame(uint8_t *top) { uint64_t *sp = (uint64_t *)top - 24; memset(sp, 0, 192); sp[11] = (uint64_t)body; return (uint8_t *)sp; }
#else
__asm__(".text\n.globl switch_to\nswitch_to:\n push %rbx\n push %rbp\n push %r12\n push %r13\n push %r14\n push %r15\n mov %rsp,(%rdi)\n mov %rsi,%rsp\n"
        " pop %r15\n pop %r14\n pop %r13\n pop %r12\n pop %rbp\n pop %rbx\n ret\n");
#define SAVED(to) __asm__ volatile("mov %%rbx,0(%0); mov %%rbp,8(%0); mov %%r12,16(%0); mov %%r13,24(%0); mov %%r14,32(%0); mov %%r15,40(%0)" :: "r"(memset(to, 0, sizeof to)) : "memory")
static uint8_t *first_frame(uint8_t *top) { uint64_t *sp = (uint64_t *)top - 8; sp[6] = (uint64_t)body; sp[7] = 0; return (uint8_t *)sp; }
#endif
"""

# The function's arguments pass through; the callee-saved registers hold known values while it runs.
CHECKED = r"""
#if defined(__aarch64__)
int64_t enter(fn f, int64_t a, int64_t b, int64_t c, int64_t d, uint8_t *m, double g, uint64_t *after, uint64_t const *marks) __asm__("enter");
#define PAIRS(op, base) " " op " x19,x20,[" base "]\n " op " x21,x22,[" base ",#16]\n " op " x23,x24,[" base ",#32]\n " op " x25,x26,[" base ",#48]\n " op " x27,x28,[" base ",#64]\n " \
  op " d8,d9,[" base ",#80]\n " op " d10,d11,[" base ",#96]\n " op " d12,d13,[" base ",#112]\n " op " d14,d15,[" base ",#128]\n"
__asm__(".text\n.globl enter\n.p2align 2\nenter:\n sub sp,sp,#176\n" PAIRS("stp", "sp") " stp x29,x30,[sp,#144]\n str x6,[sp,#160]\n mov x9,x0\n mov x0,x1\n mov x1,x2\n mov x2,x3\n mov x3,x4\n mov x4,x5\n" PAIRS("ldp", "x7")
        " mov x29,sp\n blr x9\n mov x10,sp\n sub x10,x10,x29\n ldr x9,[sp,#160]\n" PAIRS("stp", "x9") " str x10,[x9,#144]\n" PAIRS("ldp", "sp") " ldp x29,x30,[sp,#144]\n add sp,sp,#176\n ret\n");
static int64_t checked(fn f, int64_t a, int64_t b, int32_t c, int32_t d, double g, uint8_t *m) {
  uint64_t marks[18], after[19];
  for (int k = 0; k < 18; k++) marks[k] = 0x1badb002deadbeefull + (uint64_t)k * 0x0101010101010101ull;
  int64_t r = enter(f, a, b, c, d, m, g, after, marks);
  for (int k = 0; k < 18; k++) if (after[k] != marks[k]) wrong("a callee-saved register changed");
  if (after[18]) wrong("the frame register or the stack pointer changed");
  return r;
}
#else
static uint64_t const marks[5] __attribute__((used)) = {0x1badb002deadbeef, 0x2badb002deadbeef, 0x3badb002deadbeef, 0x4badb002deadbeef, 0x5badb002deadbeef};
int64_t enter(fn f, int64_t a, int64_t b, int64_t c, int64_t d, uint8_t *m, double g, uint64_t *after);
__asm__(".text\n.globl enter\nenter:\n push %rbx\n push %rbp\n push %r12\n push %r13\n push %r14\n push %r15\n mov 56(%rsp),%rax\n push %rax\n"
        " mov %rdi,%rax\n mov %rsi,%rdi\n mov %rdx,%rsi\n mov %rcx,%rdx\n mov %r8,%rcx\n mov %r9,%r8\n"
        " mov marks(%rip),%rbx\n mov marks+8(%rip),%r12\n mov marks+16(%rip),%r13\n mov marks+24(%rip),%r14\n mov marks+32(%rip),%r15\n mov %rsp,%rbp\n"
        " call *%rax\n pop %rcx\n mov %rbx,(%rcx)\n mov %r12,8(%rcx)\n mov %r13,16(%rcx)\n mov %r14,24(%rcx)\n mov %r15,32(%rcx)\n lea -8(%rsp),%rdx\n sub %rbp,%rdx\n mov %rdx,40(%rcx)\n"
        " pop %r15\n pop %r14\n pop %r13\n pop %r12\n pop %rbp\n pop %rbx\n ret\n");
static int64_t checked(fn f, int64_t a, int64_t b, int32_t c, int32_t d, double g, uint8_t *m) {
  uint64_t after[6];
  int64_t r = enter(f, a, b, c, d, m, g, after);
  for (int k = 0; k < 5; k++) if (after[k] != marks[k]) wrong("a callee-saved register changed");
  if (after[5]) wrong("the frame register changed");
  return r;
}
#endif
"""


def sources():
    """The two C files: the program and the runtime are one, since they share the heap."""
    text = code.C.split("#ifdef HELPERS")[0] + RUNTIME.replace("LAYOUTS", layout_table()).replace("\nSWITCH\n", "\n" + SWITCH)
    text += MAIN.replace("\nCHECKED\n", "\n" + CHECKED)
    helpers = code.C.split("#ifdef HELPERS\n")[1].split("#else")[0]
    return {"main": text, "helpers": code.C.split("#ifdef HELPERS")[0] + helpers}

