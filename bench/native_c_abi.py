#!/usr/bin/env python3
"""The C calling conventions of the port against clang's, over random signatures (bench/native_c_abi_exercise.sh).

One seed is one C file and one iyi program over it: structs, unions, packed structs, arrays in structs, 128-bit integers
and every scalar, passed and returned by value in lib calls (some variadic), in calls through a proc of a C function, in
calls C makes of a proc literal and of a program's own `fun`, in calls the program makes of both, and through external
variables. Both sides print every number they receive.

  native_c_abi.py signatures WORK TOOL CLANG TRIPLE FIRST LAST
      every C function's signature in the IR the tool writes against the one clang writes for TRIPLE: where each
      argument's registers and bytes are, and whether a narrow number is extended
  native_c_abi.py run WORK TOOL DRIVER CLANG TRIPLE FIRST LAST [TIER...]
      the programs, compiled for this host by the tool (`--emit ir`) and the object driver, linked with clang's C at -O2,
      print what they must; a TIER is `default` or `release`. For TRIPLE wasm32-wasi CLANG is wasi-sdk's and WASMTIME runs them

Exit status: 0 when all agree, 1 when one differs, 2 when nothing could be compared.
"""
import os
import random
import re
import subprocess
import sys

# name: (C type, iyi type, bytes)
SCALARS = {
    "i8": ("int8_t", "Int8", 1), "u8": ("uint8_t", "UInt8", 1),
    "i16": ("int16_t", "Int16", 2), "u16": ("uint16_t", "UInt16", 2),
    "i32": ("int32_t", "Int32", 4), "u32": ("uint32_t", "UInt32", 4),
    "i64": ("int64_t", "Int64", 8), "u64": ("uint64_t", "UInt64", 8),
    "f32": ("float", "Float32", 4), "f64": ("double", "Float64", 8),
    "bool": ("bool", "Bool", 1), "ptr": ("void*", "Void*", 8),
    "i128": ("__int128", "Int128", 16),
}
FLOATS = ("f32", "f64")
NARROW = ("i8", "u8", "i16", "u16")
CLANG_TRIPLES = {"aarch64-apple-darwin": "arm64-apple-macos12"}


class Scalar:
    def __init__(self, kind):
        self.kind = kind
        self.c, self.iyi, _ = SCALARS[kind]


class FixedArray:
    def __init__(self, element, count):
        self.element = element
        self.count = count
        self.iyi = f"StaticArray({element.iyi}, {count})"


class Record:
    def __init__(self, name, fields, union, packed):
        self.name = self.c = name
        self.iyi = f"C::{name}"
        self.fields = fields  # [(name, type)]
        self.union = union
        self.packed = packed


def layout(kind):
    """The size and alignment of a type, and its scalars as (offset, size, is it a float)."""
    if isinstance(kind, Scalar):
        size = SCALARS[kind.kind][2]
        return size, size, [(0, size, kind.kind in FLOATS)]
    if isinstance(kind, FixedArray):
        size, align, leaves = layout(kind.element)
        return size * kind.count, align, [(size * n + at, *leaf) for n in range(kind.count) for at, *leaf in leaves]
    end, align, placed = 0, 1, []
    for _, field in kind.fields:
        size, field_align, leaves = layout(field)
        field_align = 1 if kind.packed else field_align
        align = max(align, field_align)
        start = 0 if kind.union else -(-end // field_align) * field_align
        placed += [(start + at, *leaf) for at, *leaf in leaves]
        end = max(end, start + size)
    return -(-end // align) * align, align, placed


def registers(kind):
    """How many integer and floating-point registers System V passes a type in, or None for memory."""
    size, _, leaves = layout(kind)
    if size > 16 or any(at % width for at, width, _ in leaves):
        return None
    eightbytes = {}
    for at, width, is_float in leaves:
        for n in range(at // 8, (at + width + 7) // 8):
            eightbytes[n] = eightbytes.get(n, True) and is_float
    return sum(not one for one in eightbytes.values()), sum(eightbytes.values())


class Program:
    """The C file, the iyi program and the lines both print, for one seed."""

    def __init__(self, seed, address_bits=64):
        self.seed = seed
        self.address_bits = address_bits
        self.random = random.Random(seed)
        self.records = []
        self.temporaries = 0
        self.c = [
            "#include <stdint.h>", "#include <stdbool.h>", "#include <stdarg.h>",
            "extern int printf(const char*, ...); extern int fflush(void*); extern void *memset(void*, int, __SIZE_TYPE__);",
            # A frame the caller did not leave on a 16-byte boundary shows here.
            "#ifdef __wasm__\n#define MISPLACED 0\n#else\n#define MISPLACED (((unsigned long long)__builtin_frame_address(0)) & 15)\n#endif",
            'void out(long long x) { if (MISPLACED) printf("ALIGN\\n"); printf("%lld\\n", x); fflush(0); }',
            "volatile long long ints[12] = {1,2,3,4,5,6,7,8,9,10,11,12};",
            "volatile double doubles[12] = {1,2,3,4,5,6,7,8,9,10,11,12};",
        ]
        self.lib = ["  fun out(x : Int64)"]
        self.exports = []
        self.defs = []
        self.calls = []
        self.want = []
        for _ in range(self.random.randrange(4, 9)):
            self.add_record(self.random.randrange(3))
        self.declare_records()
        for index in range(self.random.randrange(5, 9)):
            self.add_function(index)

    # ---- types and values

    def scalar(self, floats=0.35):
        if self.random.random() < floats:
            return Scalar(self.random.choice(["f32", "f64", "f32"]))
        return Scalar(self.random.choice([k for k in SCALARS if k not in FLOATS]))

    def any_type(self, records=0.55):
        return self.random.choice(self.records) if self.random.random() < records else self.scalar()

    def add_record(self, depth):
        r = self.random
        union = r.random() < 0.2
        packed = not union and r.random() < 0.2
        floats = r.choice([0, 0.3, 1, 1])
        same = r.choice(FLOATS) if r.random() < 0.3 else None  # a homogeneous float aggregate, often
        fields = []
        for index in range(r.choice([1, 1, 2, 2, 2, 3, 3, 4, 5])):
            roll = r.random()
            if depth < 2 and roll < 0.18 and self.records:
                kind = r.choice(self.records)
            elif roll < 0.32:
                kind = FixedArray(Scalar(same) if same else self.scalar(floats), r.choice([1, 2, 3, 4]))
            else:
                kind = Scalar(same) if same else self.scalar(floats)
            fields.append((f"m{index}", kind))
        packed = packed and not any(self.holds_i128(kind) for _, kind in fields)
        self.records.append(Record(f"S{len(self.records)}", fields, union, packed))

    def holds_i128(self, kind):
        if isinstance(kind, Scalar):
            return kind.kind == "i128"
        if isinstance(kind, FixedArray):
            return self.holds_i128(kind.element)
        return any(self.holds_i128(field) for _, field in kind.fields)

    def value(self, kind):
        r = self.random
        if isinstance(kind, FixedArray):
            return [self.value(kind.element) for _ in range(kind.count)]
        if isinstance(kind, Record):
            if kind.union:
                member = r.randrange(len(kind.fields))
                return (member, self.value(kind.fields[member][1]))
            return [self.value(field) for _, field in kind.fields]
        name = kind.kind
        if name in FLOATS:
            return r.randrange(-2000, 2000) * 0.5
        if name == "bool":
            return r.randrange(2)
        if name == "ptr":
            return r.randrange(1, 2**47) % 2**self.address_bits
        if name == "i128":
            return r.randrange(-2**62, 2**62)
        bits = min(SCALARS[name][2] * 8, 62)
        if name[0] == "u":
            return r.choice([r.randrange(2**bits), 2**bits - 1 - r.randrange(5)])
        return r.choice([r.randrange(-2**(bits - 1), 2**(bits - 1)), -1 - r.randrange(5)])

    def shown(self, kind, value):
        if isinstance(kind, Scalar):
            return [str(int(value * 2)) if kind.kind in FLOATS else str(value)]
        if isinstance(kind, FixedArray):
            return [line for item in value for line in self.shown(kind.element, item)]
        if kind.union:
            return self.shown(kind.fields[value[0]][1], value[1])
        return [line for (_, field), item in zip(kind.fields, value) for line in self.shown(field, item)]

    def temporary(self):
        self.temporaries += 1
        return f"t{self.temporaries}"

    # ---- the C side

    def c_literal(self, kind, value):
        name = kind.kind
        if name == "f32":
            return f"{value!r}f"
        if name == "f64":
            return repr(value)
        if name == "ptr":
            return f"(void*){value}LL"
        if name == "u64":
            return f"{value}ULL"
        return f"({kind.c})({value}LL)"

    def c_fill(self, path, kind, value, lines):
        if isinstance(kind, Scalar):
            lines.append(f"{path} = {self.c_literal(kind, value)};")
        elif isinstance(kind, FixedArray):
            for index, item in enumerate(value):
                self.c_fill(f"{path}[{index}]", kind.element, item, lines)
        elif kind.union:
            self.c_fill(f"{path}.{kind.fields[value[0]][0]}", kind.fields[value[0]][1], value[1], lines)
        else:
            for (name, field), item in zip(kind.fields, value):
                self.c_fill(f"{path}.{name}", field, item, lines)

    def c_build(self, kind, value, lines):
        if isinstance(kind, Scalar):
            return self.c_literal(kind, value)
        name = self.temporary()
        lines.append(f"{kind.c} {name}; memset(&{name}, 0x5a, sizeof {name});")
        self.c_fill(name, kind, value, lines)
        return name

    def c_show(self, path, kind, value, lines):
        if isinstance(kind, Scalar):
            lines.append(f"out((long long)(({path}) * 2));" if kind.kind in FLOATS else f"out((long long)({path}));")
        elif isinstance(kind, FixedArray):
            for index, item in enumerate(value):
                self.c_show(f"{path}[{index}]", kind.element, item, lines)
        elif kind.union:
            self.c_show(f"{path}.{kind.fields[value[0]][0]}", kind.fields[value[0]][1], value[1], lines)
        else:
            for (name, field), item in zip(kind.fields, value):
                self.c_show(f"{path}.{name}", field, item, lines)

    def declare_records(self):
        for record in self.records:
            fields = " ".join(
                f"{kind.element.c} {name}[{kind.count}];" if isinstance(kind, FixedArray) else f"{kind.c} {name};"
                for name, kind in record.fields)
            packed = "__attribute__((packed)) " if record.packed else ""
            self.c.append(f"typedef {'union' if record.union else 'struct'} {packed}{{ {fields} }} {record.name};")
            if record.packed:
                self.lib.append("  @[Packed]")
            self.lib.append(f"  {'union' if record.union else 'struct'} {record.name}")
            for name, kind in record.fields:
                self.lib.append(f"    {name} : {self.in_lib(kind)}")
            self.lib.append("  end")

    # ---- the iyi side

    def in_lib(self, kind):
        if isinstance(kind, FixedArray):
            return f"{self.in_lib(kind.element)}[{kind.count}]"
        return kind.iyi.replace("C::", "")

    def iyi_literal(self, kind, value):
        name = kind.kind
        opaque = self.random.random() < 0.6
        if name == "bool":
            text = "true" if value else "false"
        elif name == "ptr":
            text = f"Pointer(Void).new({value}_u64)"
        elif name in FLOATS:
            text = f"{value!r}_{name}"
        else:
            text = f"{value}_{name}"
        if name in NARROW and opaque:
            # What lies above the number in its register is left over from a sum.
            bits = int(name[1:])
            low = 0 if name[0] == "u" else -(1 << (bits - 1))
            first = self.random.randrange(low, low + (1 << bits))
            second = (value - first - low) % (1 << bits) + low
            return f"(id({first}_{name}) &+ id({second}_{name}))"
        return f"id({text})" if opaque else text

    def iyi_build(self, kind, value, lines):
        if isinstance(kind, Scalar):
            return self.iyi_literal(kind, value)
        name = self.temporary()
        if isinstance(kind, FixedArray):
            lines.append(f"{name} = uninitialized {kind.iyi}")
            for index, item in enumerate(value):
                text = self.iyi_build(kind.element, item, lines)
                lines.append(f"(pointerof({name}).as(Pointer({kind.element.iyi})) + {index}).value = {text}")
            return name
        lines.append(f"{name} = {kind.iyi}.new")
        members = [(kind.fields[value[0]], value[1])] if kind.union else list(zip(kind.fields, value))
        for (field, field_kind), item in members:
            text = self.iyi_build(field_kind, item, lines)
            lines.append(f"{name}.{field} = {text}")
        return name

    def iyi_show(self, path, kind, value, lines):
        if isinstance(kind, Scalar):
            text = {
                "f32": f"({path}.to_f64 * 2.0).to_i64", "f64": f"({path} * 2.0).to_i64",
                "bool": f"({path} ? 1 : 0)", "ptr": f"{path}.address", "i128": f"{path}.to_i64",
            }.get(kind.kind, path)
            lines.append(f"C.out({text}.to_i64)")
        elif isinstance(kind, FixedArray):
            name = self.temporary()
            lines.append(f"{name} = {path}")
            for index, item in enumerate(value):
                self.iyi_show(f"(pointerof({name}).as(Pointer({kind.element.iyi})) + {index}).value", kind.element, item, lines)
        elif kind.union:
            self.iyi_show(f"{path}.{kind.fields[value[0]][0]}", kind.fields[value[0]][1], value[1], lines)
        else:
            for (name, field), item in zip(kind.fields, value):
                self.iyi_show(f"{path}.{name}", field, item, lines)

    # ---- functions

    def settle_i128(self, args, result):
        """An i128 that finds one register left goes to the stack whole, and the next integer takes that register (psABI
        3.2.3, gcc, clang 21); clang 18 leaves it empty. No signature here asks which of them compiled the C half."""
        integers = 5 if result and registers(result) is None else 6
        floats = 8
        for n, kind in enumerate(args):
            needed = registers(kind)
            if needed is None:
                continue
            if isinstance(kind, Scalar) and kind.kind == "i128" and integers == 1:
                if any((registers(later) or (0,))[0] for later in args[n + 1:]):
                    args[n] = Scalar("i64")
                    integers = 0
            elif needed[0] <= integers and needed[1] <= floats:
                integers -= needed[0]
                floats -= needed[1]

    def add_function(self, index):
        r = self.random
        args = [self.any_type() for _ in range(r.choice([0, 1, 2, 3, 4, 6, 9, 13]))]
        result = self.any_type(0.6) if r.random() < 0.85 else None
        self.settle_i128(args, result)
        kind = r.choice(["call", "call", "call", "literal", "literal", "export", "proc", "variadic"])
        if kind == "export" and not args and result is None:
            result = Scalar("i32")
        lines = []
        if kind == "variadic":
            self.variadic(index, args, result, lines)
        elif kind in ("call", "proc"):
            self.lib_function(index, args, result, kind == "proc", lines)
        else:
            self.called_by_c(index, args, result, kind == "export", lines)
        if r.random() < 0.3:
            self.external_variable(index, lines)
        self.defs.append(f"def d{index}\n" + "\n".join("  " + line for line in lines) + "\nend")
        self.calls.append(f"d{index}")

    def received(self, args, values, result, returned, lines):
        """What the body of an iyi function does: prints what it was given and answers the result."""
        for position, (kind, value) in enumerate(zip(args, values)):
            self.iyi_show(f"a{position}", kind, value, lines)
        lines.append(self.iyi_build(result, returned, lines) if result else "nil")

    def call_from_iyi(self, callee, args, values, result, returned, lines, first=()):
        texts = [self.iyi_build(kind, value, lines) for kind, value in zip(args, values)]
        call = f"{callee}({', '.join(texts)})"
        self.want += list(first)
        self.want += [line for kind, value in zip(args, values) for line in self.shown(kind, value)]
        if result:
            name = self.temporary()
            lines.append(f"{name} = {call}")
            self.iyi_show(name, result, returned, lines)
            self.want += self.shown(result, returned)
        else:
            lines.append(call)

    def lib_function(self, index, args, result, through_proc, lines):
        values = [self.value(kind) for kind in args]
        returned = self.value(result) if result else None
        body = []
        for position, (kind, value) in enumerate(zip(args, values)):
            self.c_show(f"a{position}", kind, value, body)
        if result:
            body.append(f"return {self.c_build(result, returned, body)};")
        parameters = ", ".join(f"{kind.c} a{position}" for position, kind in enumerate(args)) or "void"
        self.c.append(f"{result.c if result else 'void'} f{index}({parameters}) {{ {' '.join(body)} }}")
        declared = ", ".join(f"a{position} : {self.in_lib(kind)}" for position, kind in enumerate(args))
        self.lib.append(f"  fun f{index}({declared})" + (f" : {self.in_lib(result)}" if result else ""))
        if through_proc:
            lines.append(f"g = ->C.f{index}")
        self.call_from_iyi("g.call" if through_proc else f"C.f{index}", args, values, result, returned, lines)

    def variadic(self, index, args, result, lines):
        args = args or [Scalar("i32")]
        fixed = min(len(args), self.random.randrange(1, 3))
        # The parameter before `...` may not be of a type C promotes.
        if isinstance(args[fixed - 1], Scalar) and args[fixed - 1].kind in NARROW + ("f32", "bool"):
            args[fixed - 1] = Scalar("i32")
        values = [self.value(kind) for kind in args]
        returned = self.value(result) if result else None
        body = [f"va_list more; va_start(more, a{fixed - 1});"]
        for position, (kind, value) in enumerate(zip(args, values)):
            if position >= fixed:
                taken = kind.c
                if isinstance(kind, Scalar):
                    taken = "int" if kind.kind in NARROW + ("bool",) else "double" if kind.kind == "f32" else kind.c
                body.append(f"{taken} a{position} = va_arg(more, {taken});")
            self.c_show(f"a{position}", kind, value, body)
        body.append("va_end(more);")
        if result:
            body.append(f"return {self.c_build(result, returned, body)};")
        parameters = ", ".join(f"{kind.c} a{position}" for position, kind in enumerate(args[:fixed]))
        self.c.append(f"{result.c if result else 'void'} f{index}({parameters}, ...) {{ {' '.join(body)} }}")
        declared = ", ".join(f"a{position} : {self.in_lib(kind)}" for position, kind in enumerate(args[:fixed]))
        self.lib.append(f"  fun f{index}({declared}, ...)" + (f" : {self.in_lib(result)}" if result else ""))
        self.call_from_iyi(f"C.f{index}", args, values, result, returned, lines)

    def called_by_c(self, index, args, result, exported, lines):
        values = [self.value(kind) for kind in args]
        returned = self.value(result) if result else None
        c_result = result.c if result else "void"
        types = ", ".join(kind.c for kind in args) or "void"
        body = []
        texts = [self.c_build(kind, value, body) for kind, value in zip(args, values)]
        # What the C function keeps in callee-saved registers across the call.
        kept = self.random.random() < 0.5
        if kept:
            body.append(" ".join(f"long long i{n} = ints[{n}]; double e{n} = doubles[{n}];" for n in range(12)))
        callee = f"x{self.seed}_{index}" if exported else "g"
        body.append((f"{c_result} r = " if result else "") + f"{callee}({', '.join(texts)});")
        after = []
        if kept:
            body.append("out(" + " + ".join(f"i{n} * {n + 1} + (long long)(e{n} * {n + 3})" for n in range(12)) + ");")
            after = [str(sum((n + 1) * (n + 1) + (n + 1) * (n + 3) for n in range(12)))]
        if result:
            self.c_show("r", result, returned, body)
        shown = [line for kind, value in zip(args, values) for line in self.shown(kind, value)]
        from_c = shown + after + (self.shown(result, returned) if result else [])
        parameters = ", ".join(f"a{position} : {kind.iyi}" for position, kind in enumerate(args))
        inside = []
        self.received(args, values, result, returned, inside)
        text = "\n".join("  " + line for line in inside)
        if exported:
            self.c.append(f"extern {c_result} {callee}({types}); void f{index}(void) {{ {' '.join(body)} }}")
            self.lib.append(f"  fun f{index}")
            self.exports.append(f"fun {callee}({parameters})" + (f" : {result.iyi}" if result else "") + f"\n{text}\nend")
            lines.append(f"C.f{index}")
            self.want += from_c
            self.call_from_iyi(callee, args, values, result, returned, lines)
            return
        self.c.append(f"void f{index}({c_result} (*g)({types})) {{ {' '.join(body)} }}")
        self.lib.append(f"  fun f{index}(g : ({', '.join(self.in_lib(kind) for kind in args)}) -> {self.in_lib(result) if result else 'Nil'})")
        lines += [f"g = ->({parameters}) {{", text, "}", f"C.f{index}(g)"]
        self.want += from_c
        self.call_from_iyi("g.call", args, values, result, returned, lines)
        if self.random.random() < 0.5:  # the same literal, closing over a local
            lines += ["k = id(5_i64)", f"h = ->({parameters}) {{", "  C.out(k)", text, "}"]
            self.call_from_iyi("h.call", args, values, result, returned, lines, ["5"])

    def external_variable(self, index, lines):
        kind = self.any_type(0.8)
        value = self.value(kind)
        body = []
        self.c_show(f"v{index}", kind, value, body)
        self.c.append(f"{kind.c} v{index}; void w{index}(void) {{ {' '.join(body)} }}")
        self.lib += [f"  $v{index} : {self.in_lib(kind)}", f"  fun w{index}"]
        lines.append(f"C.v{index} = {self.iyi_build(kind, value, lines)}")
        lines.append(f"C.w{index}")
        self.iyi_show(f"C.v{index}", kind, value, lines)
        self.want += self.shown(kind, value) * 2

    def write(self, base):
        source = ['@[Unsafe("calls C")]', "import std/int", "import std/float", "lib C"] + self.lib + ["end"]
        source += ["def id(x : T) : T forall T", '  Program.args.size > 5 ? raise("no") : x', "end"]
        source += self.exports + self.defs + self.calls
        for suffix, lines in ((".c", self.c), (".iyi", source), (".want", self.want)):
            with open(base + suffix, "w", encoding="utf-8", newline="\n") as out:
                out.write("\n".join(lines) + "\n")


# ---- signatures in LLVM IR


class Signatures:
    """The C functions an IR text defines, or calls (a call says what its arguments are), as where each part travels."""

    FUNCTION = re.compile(r'@"?([fx]\d+(?:_\d+)?)"?\(')

    def __init__(self, text, triple, calls):
        self.arm = triple.startswith(("aarch64", "arm64"))
        self.windows = "windows" in triple
        # AAPCS64 leaves the high bits of a narrow argument to whoever reads them; Apple's variant and the others have the
        # caller extend it. The port extends on both sides everywhere, which AAPCS64 allows.
        self.told = not (self.arm and "linux" in triple)
        self.types = {name.replace('"', ""): body for name, body in re.findall(r'^(%"[^"]+"|%[^\s"=]+) = type (.*)$', text, re.M)}
        self.found = {}
        for line in text.split("\n"):
            head = re.match(r"(define|declare) ", line)
            call = re.search(r"\b(?:call|invoke) ", line) if calls else None
            if (head is None and call is None) or (calls and line.startswith("declare")):
                continue
            name = self.FUNCTION.search(line)
            if name is None:
                continue
            start = name.end() - 1
            before = line[head.end():name.start()] if head else self.without_type(line[call.end():name.start()].strip())
            parameters = self.split(line[start + 1:self.closing(line, start)])
            self.found[name[1]] = self.places(self.passed(before, True), [self.passed(p, False) for p in parameters])

    @staticmethod
    def without_type(text):
        """A call of a function type writes `RESULT (PARAMETERS) @f`: the result alone."""
        return re.sub(r"\([^()]*(\([^()]*\)[^()]*)*\)\s*$", "", text)

    @staticmethod
    def closing(text, start):
        depth, quoted = 0, False
        for index in range(start, len(text)):
            char = text[index]
            if char == '"':
                quoted = not quoted
            elif not quoted and char in "([{<":
                depth += 1
            elif not quoted and char in ")]}>":
                depth -= 1
                if depth == 0:
                    return index
        raise ValueError("unbalanced: " + text[start:start + 80])

    @staticmethod
    def split(text):
        parts, depth, part, quoted = [], 0, "", False
        for char in text:
            if char == '"':
                quoted = not quoted
            elif not quoted and char in "([{<":
                depth += 1
            elif not quoted and char in ")]}>":
                depth -= 1
            if char == "," and depth == 0 and not quoted:
                parts.append(part.strip())
                part = ""
            else:
                part += char
        return parts + [part.strip()] if part.strip() else parts

    def layout(self, text):
        """The size, alignment and leaves [(offset, "I" or "S")] of an IR type."""
        text = text.strip()
        if text.startswith("%"):
            return self.layout(self.types[text.replace('"', "")])
        packed = text.startswith("<{")
        if packed or text.startswith("{"):
            offset, widest, leaves = 0, 1, []
            for field in self.split(text[2:-2] if packed else text[1:-1]):
                size, align, inside = self.layout(field)
                align = 1 if packed else align
                offset = -(-offset // align) * align
                widest = max(widest, align)
                leaves += [(offset + at, kind) for at, kind in inside]
                offset += size
            return -(-offset // widest) * widest, widest, leaves
        if text.startswith("["):
            count, element = text[1:-1].split(" x ", 1)
            size, align, inside = self.layout(element)
            return size * int(count), align, [(size * n + at, kind) for n in range(int(count)) for at, kind in inside]
        if text in ("float", "double", "<2 x float>"):
            size = 4 if text == "float" else 8
            return size, size, [(0, "S")]
        if text == "ptr":
            return 8, 8, [(0, "I")]
        if text == "<2 x i64>":  # Win64's __int128 result
            return 16, 16, [(0, "I"), (8, "I")]
        bits = int(re.fullmatch(r"i(\d+)", text)[1])
        size = 1
        while size * 8 < bits:
            size *= 2
        return size, size, [(0, "I")] if bits <= 64 else [(0, "I"), (8, "I")]

    def passed(self, text, result):
        """An argument or a result: one entry per register's worth, or one for bytes in memory."""
        if text == "...":
            return ["..."]
        attributes = ""
        for name in ("byval", "sret", "range", "captures", "initializes", "nofpclass", "align", "dereferenceable"):
            at = re.search(r"\b" + name + r"\(", text)
            while at:
                end = self.closing(text, at.end() - 1) + 1
                attributes += " " + text[at.start():end]
                text = text[:at.start()] + text[end:]
                at = re.search(r"\b" + name + r"\(", text)
        aligned = re.search(r"\balign (\d+)", text)
        extended = re.search(r"\b(signext|zeroext)\b", text)
        body = re.search(r'(%"[^"]+"|%(?:struct|union)\.\w+|[\[{<].*|\b(?:void|float|double|ptr|i\d+)\b)', text)[1]
        if body[0] in "[{<":
            body = body[:self.closing(body, 0) + 1]
        if body == "void":
            return []
        memory = re.search(r"\b(byval|sret)\(", attributes)
        if memory:
            size, align, _ = self.layout(attributes[memory.end():self.closing(attributes, memory.end() - 1)])
            if memory[1] == "sret":
                return [f"result:{size}"]
            return [f"bytes:{size}:{16 if align == 16 or (aligned and aligned[1] == '16') else 8}"]
        size, _, leaves = self.layout(body)
        if body[0] in "[{%<":
            if self.arm and len(leaves) > 1 and all(kind == "S" for _, kind in leaves):
                return [f"floats:{len(leaves)}x{size // len(leaves)}"]
            words = {}
            for at, kind in leaves:
                words[at // 8] = "I" if "I" in (kind, words.get(at // 8)) else "S"
            return [words[word] for word in sorted(words)]
        if body == "i128":
            # Win64 passes one by address; its result, in xmm0, is the native back end's.
            return ["I"] if self.windows and not result else ["I", "I"]
        return [leaves[0][1] + (":" + extended[1] if extended and self.told else "")]

    def places(self, result, parameters):
        """The registers each argument is in; System V also says where the ones left over are on the stack."""
        parts = [part for parameter in parameters for part in parameter]
        variadic = "..." in parts
        parts = [part for part in parts if part != "..."]
        if self.arm or self.windows:
            return result, parts, variadic
        integers, floats, stack, placed = 6, 8, 0, []
        for part in parts:
            if part.startswith("bytes:"):
                _, size, align = part.split(":")
                stack = -(-stack // int(align)) * int(align)
                placed.append(f"stack+{stack}")
                stack += -(-int(size) // 8) * 8
            elif part[0] == "S" and floats:
                floats -= 1
                placed.append(part)
            elif part[0] != "S" and integers:
                integers -= 1
                placed.append(part)
            else:
                placed.append(f"stack+{stack}")
                stack += 8
        return result, placed, variadic


# ---- the two checks


def compile_ir(tool, triple, source, output, release=False):
    done = subprocess.run([tool, source, "-o", output, "--target", triple, "--prelude", "--emit", "ir"] + (["--release"] if release else []),
                          capture_output=True, text=True, encoding="utf-8", errors="replace")
    if done.returncode == 0 and os.path.exists(output):
        return None
    lines = [line for line in (done.stderr + done.stdout).split("\n") if line.strip()]
    return lines[0] if lines else f"exit {done.returncode}"


def signatures(work, tool, clang, triple, seeds):
    compared = differ = refused = 0
    distinct = set()
    for seed in seeds:
        base = os.path.join(work, f"p{seed}")
        Program(seed).write(base)
        subprocess.run([clang, "-target", CLANG_TRIPLES.get(triple, triple), "-ffreestanding", "-w", "-O0", "-S", "-emit-llvm",
                        base + ".c", "-o", base + ".ll"], check=True)
        why = compile_ir(tool, triple, base + ".iyi", base + ".ir")
        if why:
            refused += 1
            print(f"seed {seed}: not compiled: {why[:300]}")
            continue
        with open(base + ".ll", encoding="utf-8") as text:
            wanted = Signatures(text.read(), triple, False).found
        with open(base + ".ir", encoding="utf-8") as text:
            given = Signatures(text.read(), triple, True).found
        for name, (result, parts, variadic) in wanted.items():
            if name not in given:
                continue  # called through a proc, or never: the `run` check has those
            port_result, port_parts, _ = given[name]
            port_parts = port_parts[:len(parts)] if variadic else port_parts
            compared += 1
            distinct.add(str((result, parts)))
            if (result, parts) != (port_result, port_parts):
                differ += 1
                print(f"seed {seed} {name}: clang {result} {parts}\n{' ' * 6}the port {port_result} {port_parts}")
        for suffix in (".ll", ".ir"):
            os.remove(base + suffix)
    print(f"{triple}: {compared} signatures ({len(distinct)} distinct), {differ} differ, {refused} not compiled")
    return 2 if compared == 0 else 1 if differ or refused else 0


def run(work, tool, driver, clang, triple, seeds, tiers):
    runs = bad = 0
    libraries = {"darwin": ["-framework", "Security"], "linux": ["-lm", "-lpthread", "-ldl", "-rdynamic"]}
    if sys.platform == "win32":
        link = ["-fuse-ld=lld", "-Wl,/stack:8388608"] + [f"-l{name}" for name in ("kernel32", "ws2_32", "advapi32", "crypt32", "iphlpapi")]
    else:
        link = libraries.get(sys.platform, [])
    wasm = triple == "wasm32-wasi"
    for_c, start = ["-funwind-tables"], []
    if wasm:
        for_c, link, start = ["--target=wasm32-wasi"], ["--target=wasm32-wasi"], [os.environ.get("WASMTIME", "wasmtime")]
    for seed in seeds:
        base = os.path.join(work, f"p{seed}")
        program = Program(seed, 32 if wasm else 64)
        program.write(base)
        subprocess.run([clang, "-w", "-O2", *for_c, "-c", base + ".c", "-o", base + ".c.o"], check=True)
        for tier in tiers:
            runs += 1
            why = compile_ir(tool, triple, base + ".iyi", base + ".ir", tier == "release")
            if not why:
                done = subprocess.run([driver, "obj", base + ".ir", base + ".o"], capture_output=True, text=True, errors="replace")
                why = done.stderr.strip()[:300] or "the object driver failed" if done.returncode else None
            if not why:
                done = subprocess.run([clang, base + ".o", base + ".c.o", "-o", base + ".exe"] + link, capture_output=True, text=True, errors="replace")
                why = "link: " + done.stderr.strip()[:300] if done.returncode else None
            if not why:
                try:
                    done = subprocess.run([*start, base + ".exe"], capture_output=True, text=True, errors="replace", timeout=60, stdin=subprocess.DEVNULL)
                    lines = done.stdout.split("\n")[:-1]
                    if done.returncode or lines != program.want:
                        at = next((n for n, pair in enumerate(zip(lines, program.want)) if pair[0] != pair[1]), min(len(lines), len(program.want)))
                        got, wanted = ((some[at] if at < len(some) else "nothing") for some in (lines, program.want))
                        why = f"exit {done.returncode}, line {at + 1} is {got}, not {wanted} {done.stderr.strip()[:200]}"
                except subprocess.TimeoutExpired:
                    why = "still running after 60 s"
            if why:
                bad += 1
                print(f"seed {seed} {tier}: {why}")
        for suffix in (".o", ".c.o", ".exe", ".ir"):
            if os.path.exists(base + suffix):
                os.remove(base + suffix)
    print(f"{triple}: {runs} programs, {bad} wrong")
    return 2 if runs == 0 else 1 if bad else 0


def main(argv):
    if len(argv) == 8 and argv[1] == "signatures":
        work, tool, clang, triple = argv[2:6]
        os.makedirs(work, exist_ok=True)
        return signatures(work, tool, clang, triple, range(int(argv[6]), int(argv[7]) + 1))
    if len(argv) >= 9 and argv[1] == "run":
        work, tool, driver, clang, triple = argv[2:7]
        os.makedirs(work, exist_ok=True)
        return run(work, tool, driver, clang, triple, range(int(argv[7]), int(argv[8]) + 1), argv[9:] or ["default", "release"])
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
