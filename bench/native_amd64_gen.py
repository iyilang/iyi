#!/usr/bin/env python3
"""native_amd64_gen.py SEED OUT.ir OUT.expected

Writes one random integer program in iyi IR for x86_64 Linux, and what it must print and exit with, for the
differential run of bench/native_amd64_codegen_exercise.sh. A program is a chain of functions of eight parameters
(two arrive on the stack). Each has straight-line arithmetic at 8, 16, 32, 64 and 128 bits (a 128-bit division
calls the runtime helper the gate's stand-in runtime defines), conversions to double and
back with arithmetic and compares between them, a loop over a four-word array in its frame, a branch that joins
in a phi, and a call to the function before it. main prints each function's result with printf and exits with
seven bits of their xor.

The program is built once, as a list of nodes, and read twice: printed as IR, and evaluated here with the IR's
wrapping semantics. Every division has a positive divisor and every shift a count under its width, and a double
is converted back to an integer only where its range is known to fit, so no node's result is undefined. No double
is infinite or a NaN. The same seed always writes the same two files.
"""
import random
import sys

PARAMS = [64, 64, 32, 16, 8, 64, 64, 64]
BIN = ["add", "sub", "mul", "and", "or", "xor"]
PREDS = ["eq", "ne", "ugt", "uge", "ult", "ule", "sgt", "sge", "slt", "sle"]
EDGE = [0, 1, -1, 2, 127, 128, 255, 32767, 32768, 65535, 2147483647, 2147483648, 4294967295, 4294967296,
        -2147483648, -2147483649, 1311768467463790320, -9223372036854775808, 9223372036854775807]


def wrap(v, b):
    return v & ((1 << b) - 1)


def signed(v, b):
    return v - (1 << b) if v >> (b - 1) else v


def evaluate(op, b, args, extra=None):
    if op == "const":
        return wrap(extra, b)
    if op in BIN:
        x, y = args
        return wrap({"add": x + y, "sub": x - y, "mul": x * y, "and": x & y, "or": x | y, "xor": x ^ y}[op], b)
    if op == "shl":
        return wrap(args[0] << args[1], b)
    if op == "lshr":
        return args[0] >> args[1]
    if op == "ashr":
        return wrap(signed(args[0], b) >> args[1], b)
    if op in ("udiv", "urem"):
        return args[0] // args[1] if op == "udiv" else args[0] % args[1]
    if op in ("sdiv", "srem"):
        x, y = signed(args[0], b), signed(args[1], b)
        q = abs(x) // abs(y)
        q = -q if (x < 0) != (y < 0) else q
        return wrap(q if op == "sdiv" else x - q * y, b)
    if op == "icmp":
        x, y = args
        sx, sy = signed(x, extra[1]), signed(y, extra[1])
        return int({"eq": x == y, "ne": x != y, "ugt": x > y, "uge": x >= y, "ult": x < y, "ule": x <= y,
                    "sgt": sx > sy, "sge": sx >= sy, "slt": sx < sy, "sle": sx <= sy}[extra[0]])
    if op == "select":
        return args[1] if args[0] else args[2]
    if op == "trunc" or op == "zext":
        return wrap(args[0], b)
    if op == "sext":
        return wrap(signed(args[0], extra), b)
    if op == "sitofp":
        return float(signed(args[0], extra))
    if op == "uitofp":
        return float(args[0])
    if op in ("fadd", "fsub", "fmul"):
        x, y = args
        return x + y if op == "fadd" else (x - y if op == "fsub" else x * y)
    if op == "fptosi" or op == "fptoui":
        return wrap(int(args[0]), b)
    if op == "fcmp":
        x, y = args
        return int({"oeq": x == y, "one": x != y, "olt": x < y, "ole": x <= y, "ogt": x > y, "oge": x >= y}[extra])
    raise ValueError(op)


class Function:
    """A function's nodes by section. A node is (name, bits, op, argument names, extra)."""

    def __init__(self, rng, index):
        self.rng = rng
        self.index = index
        self.count = 0
        self.width = {}
        self.entry, self.body, self.then, self.other = [], [], [], []
        pool = []
        for k, b in enumerate(PARAMS):
            self.width["%%p%d" % k] = b
            pool.append("%%p%d" % k)
        for _ in range(rng.randint(10, 22)):
            self.random_node(self.entry, pool)
        self.stored = [self.pick(self.entry, pool, 64) for _ in range(4)]
        self.seed = self.pick(self.entry, pool, 64)
        self.trips = rng.randint(1, 12)
        self.width["%i"] = self.width["%acc"] = self.width["%cell"] = 64
        inner = pool + ["%i", "%acc", "%cell"]
        for _ in range(rng.randint(3, 8)):
            self.random_node(self.body, inner)
        self.step = self.pick(self.body, inner, 64)
        self.width["%acc2"] = 64
        after = pool + ["%acc2"]
        self.pred = rng.choice(PREDS)
        self.left = self.pick(self.entry, pool, 64)
        self.right = self.pick(self.entry, pool, 64)
        then_pool, else_pool = list(after), list(after)
        for _ in range(rng.randint(1, 5)):
            self.random_node(self.then, then_pool)
        for _ in range(rng.randint(1, 5)):
            self.random_node(self.other, else_pool)
        self.then_value = self.pick(self.then, then_pool, 64)
        self.else_value = self.pick(self.other, else_pool, 64)
        self.call_args = [self.pick(self.entry, pool, b) for b in PARAMS] if index > 0 else []

    def fresh(self, bits):
        self.count += 1
        name = "%%v%d" % self.count
        self.width[name] = bits
        return name

    def add(self, section, bits, op, args, extra=None):
        name = self.fresh(bits)
        section.append((name, bits, op, args, extra))
        return name

    def pick(self, section, pool, bits):
        """A value of `bits` bits from the pool, or a cast of one."""
        same = [v for v in pool if self.width[v] == bits]
        if same and self.rng.random() < 0.85:
            return self.rng.choice(same)
        src = self.rng.choice(pool)
        from_bits = self.width[src]
        if from_bits == bits:
            return src
        op = "trunc" if from_bits > bits else self.rng.choice(["zext", "sext"])
        name = self.add(section, bits, op, [src], from_bits)
        pool.append(name)
        return name

    def random_node(self, section, pool):
        rng = self.rng
        bits = rng.choice([8, 16, 32, 64, 64, 128])
        kind = rng.random()
        if kind < 0.40:
            name = self.add(section, bits, rng.choice(BIN), [self.pick(section, pool, bits), self.pick(section, pool, bits)])
        elif kind < 0.55:
            mask = self.add(section, bits, "const", [], bits - 1)
            count = self.add(section, bits, "and", [self.pick(section, pool, bits), mask])
            name = self.add(section, bits, rng.choice(["shl", "lshr", "ashr"]), [self.pick(section, pool, bits), count])
        elif kind < 0.70:
            op = rng.choice(["udiv", "urem", "sdiv", "srem"])
            small = self.add(section, bits, "const", [], 127)
            one = self.add(section, bits, "const", [], 1)
            low = self.add(section, bits, "and", [self.pick(section, pool, bits), small])
            divisor = self.add(section, bits, "or", [low, one])
            name = self.add(section, bits, op, [self.pick(section, pool, bits), divisor])
        elif kind < 0.85:
            flag = self.add(section, 1, "icmp", [self.pick(section, pool, bits), self.pick(section, pool, bits)], (rng.choice(PREDS), bits))
            out = rng.choice([8, 16, 32, 64, 128])
            name = self.add(section, out, "select", [flag, self.pick(section, pool, out), self.pick(section, pool, out)])
        elif kind < 0.92:
            name = self.add(section, bits, "const", [], rng.choice(EDGE) if rng.random() < 0.6 else rng.getrandbits(max(bits, 64)))
        else:
            name = self.float_node(section, pool)
        pool.append(name)

    def float_node(self, section, pool):
        """An integer made through doubles. A double is never in the pool: it lives inside one of these shapes."""
        rng = self.rng
        shape = rng.random()
        if shape < 0.4:
            # The sum, difference or product of two 32-bit values is under 2^63 in magnitude: fptosi is defined.
            fa = self.add(section, 0, "sitofp", [self.pick(section, pool, 32)], 32)
            fb = self.add(section, 0, "sitofp", [self.pick(section, pool, 32)], 32)
            f = self.add(section, 0, rng.choice(["fadd", "fsub", "fmul"]), [fa, fb])
            return self.add(section, 64, "fptosi", [f])
        if shape < 0.6:
            # Half an unsigned 64-bit value is at most 2^63 as a double: fptoui is defined, and reaches its top bit.
            one = self.add(section, 64, "const", [], 1)
            half = self.add(section, 64, "lshr", [self.pick(section, pool, 64), one])
            f = self.add(section, 0, "uitofp", [half], 64)
            return self.add(section, 64, "fptoui", [f])
        fa = self.add(section, 0, rng.choice(["sitofp", "uitofp"]), [self.pick(section, pool, 64)], 64)
        fb = self.add(section, 0, rng.choice(["sitofp", "uitofp"]), [self.pick(section, pool, 64)], 64)
        flag = self.add(section, 1, "fcmp", [fa, fb], rng.choice(["oeq", "one", "olt", "ole", "ogt", "oge"]))
        return self.add(section, 64, "select", [flag, self.pick(section, pool, 64), self.pick(section, pool, 64)])

    def run_nodes(self, nodes, env):
        for name, bits, op, args, extra in nodes:
            env[name] = evaluate(op, bits, [env[a] for a in args], extra)

    def call(self, functions, args):
        env = {"%%p%d" % k: wrap(v, b) for k, (v, b) in enumerate(zip(args, PARAMS))}
        self.run_nodes(self.entry, env)
        cells = [env[v] for v in self.stored]
        acc = env[self.seed]
        for i in range(self.trips):
            env["%i"], env["%acc"], env["%cell"] = i, acc, cells[i & 3]
            self.run_nodes(self.body, env)
            acc = wrap(acc * 33 + (env[self.step] ^ env["%cell"]), 64)
            cells[(i + 1) & 3] = acc
        env["%acc2"] = acc
        taken = evaluate("icmp", 1, [env[self.left], env[self.right]], (self.pred, 64))
        self.run_nodes(self.then if taken else self.other, env)
        result = env[self.then_value if taken else self.else_value]
        if self.index > 0:
            result ^= functions[self.index - 1].call(functions, [env[a] for a in self.call_args])
        return wrap(result ^ cells[0] ^ cells[3], 64)

    def text(self, nodes):
        out = []
        for name, bits, op, args, extra in nodes:
            t = "i%d" % bits
            if op == "const":
                out.append("  %s = add %s %d, 0" % (name, t, signed(wrap(extra, bits), bits)))
            elif op == "icmp":
                out.append("  %s = icmp %s i%d %s, %s" % (name, extra[0], extra[1], args[0], args[1]))
            elif op == "select":
                out.append("  %s = select i1 %s, %s %s, %s %s" % (name, args[0], t, args[1], t, args[2]))
            elif op in ("trunc", "zext", "sext"):
                out.append("  %s = %s i%d %s to %s" % (name, op, extra, args[0], t))
            elif op in ("sitofp", "uitofp"):
                out.append("  %s = %s i%d %s to double" % (name, op, extra, args[0]))
            elif op in ("fadd", "fsub", "fmul"):
                out.append("  %s = %s double %s, %s" % (name, op, args[0], args[1]))
            elif op in ("fptosi", "fptoui"):
                out.append("  %s = %s double %s to %s" % (name, op, args[0], t))
            elif op == "fcmp":
                out.append("  %s = fcmp %s double %s, %s" % (name, extra, args[0], args[1]))
            else:
                out.append("  %s = %s %s %s, %s" % (name, op, t, args[0], args[1]))
        return out

    def ir(self):
        sig = ", ".join("i%d %%p%d" % (b, k) for k, b in enumerate(PARAMS))
        out = ["define internal i64 @f%d(%s) {" % (self.index, sig), "entry:"]
        out += self.text(self.entry)
        out.append("  %arr = alloca [4 x i64], align 8")
        for k, v in enumerate(self.stored):
            out.append("  %%s%d = getelementptr [4 x i64], ptr %%arr, i64 0, i64 %d" % (k, k))
            out.append("  store i64 %s, ptr %%s%d, align 8" % (v, k))
        out += ["  br label %loop", "loop:",
                "  %i = phi i64 [ 0, label %entry ], [ %i2, label %loop ]",
                "  %%acc = phi i64 [ %s, label %%entry ], [ %%acc2, label %%loop ]" % self.seed,
                "  %slot = and i64 %i, 3",
                "  %cellp = getelementptr [4 x i64], ptr %arr, i64 0, i64 %slot",
                "  %cell = load i64, ptr %cellp, align 8"]
        out += self.text(self.body)
        out += ["  %scaled = mul i64 %acc, 33",
                "  %%mixed = xor i64 %s, %%cell" % self.step,
                "  %acc2 = add i64 %scaled, %mixed",
                "  %i2 = add i64 %i, 1",
                "  %next = and i64 %i2, 3",
                "  %nextp = getelementptr [4 x i64], ptr %arr, i64 0, i64 %next",
                "  store i64 %acc2, ptr %nextp, align 8",
                "  %%more = icmp slt i64 %%i2, %d" % self.trips,
                "  br i1 %more, label %loop, label %tail", "tail:",
                "  %%taken = icmp %s i64 %s, %s" % (self.pred, self.left, self.right),
                "  br i1 %taken, label %then, label %other", "then:"]
        out += self.text(self.then) + ["  br label %join", "other:"] + self.text(self.other)
        out += ["  br label %join", "join:",
                "  %%chosen = phi i64 [ %s, label %%then ], [ %s, label %%other ]" % (self.then_value, self.else_value)]
        result = "%chosen"
        if self.index > 0:
            types = ", ".join("i%d" % b for b in PARAMS)
            args = ", ".join("i%d %s" % (b, a) for b, a in zip(PARAMS, self.call_args))
            out.append("  %%inner = call i64 (%s) @f%d(%s)" % (types, self.index - 1, args))
            out.append("  %withcall = xor i64 %chosen, %inner")
            result = "%withcall"
        out += ["  %first = load i64, ptr %s0, align 8", "  %last = load i64, ptr %s3, align 8",
                "  %%r1 = xor i64 %s, %%first" % result, "  %r2 = xor i64 %r1, %last", "  ret i64 %r2", "}", ""]
        return out


def main():
    seed, ir_path, expected_path = int(sys.argv[1]), sys.argv[2], sys.argv[3]
    rng = random.Random(seed)
    functions = [Function(rng, k) for k in range(rng.randint(2, 5))]
    out = ["; iyi-ir 1", 'module "gen%d"' % seed, 'target triple = "x86_64-unknown-linux-gnu"',
           'target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"',
           "; Written by bench/native_amd64_gen.py %d." % seed,
           "declare external i32 @printf(ptr, ...)",
           "declare external i128 @__iyi_native_divti3(i128, i128)", "declare external i128 @__iyi_native_udivti3(i128, i128)",
           "declare external i128 @__iyi_native_modti3(i128, i128)", "declare external i128 @__iyi_native_umodti3(i128, i128)",
           '@fmt = private constant [5 x i8] c"%ld\\0A\\00"', ""]
    for fn in functions:
        out += fn.ir()
    out += ["define i32 @main() {", "entry:"]
    lines, total = [], 0
    types = ", ".join("i%d" % b for b in PARAMS)
    for fn in functions:
        args = [rng.choice(EDGE) if rng.random() < 0.3 else rng.getrandbits(64) for _ in PARAMS]
        text = ", ".join("i%d %d" % (b, signed(wrap(a, b), b)) for a, b in zip(args, PARAMS))
        out.append("  %%r%d = call i64 (%s) @f%d(%s)" % (fn.index, types, fn.index, text))
        out.append("  %%w%d = call i32 (ptr, ...) @printf(ptr @fmt, i64 %%r%d)" % (fn.index, fn.index))
        out.append("  %%x%d = xor i64 %s, %%r%d" % (fn.index, "0" if fn.index == 0 else "%%x%d" % (fn.index - 1), fn.index))
        value = fn.call(functions, args)
        lines.append(str(signed(value, 64)))
        total ^= value
    out += ["  %%low = and i64 %%x%d, 127" % (len(functions) - 1), "  %status = trunc i64 %low to i32", "  ret i32 %status", "}"]
    with open(ir_path, "w", encoding="utf-8") as f:
        f.write("\n".join(out) + "\n")
    with open(expected_path, "w", encoding="utf-8") as f:
        f.write("".join(line + "\n" for line in lines) + "status %d\n" % (total & 127))


if __name__ == "__main__":
    main()
