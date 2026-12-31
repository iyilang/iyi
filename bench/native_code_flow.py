#!/usr/bin/env python3
"""native_code_flow.py WORK OPT CG LLC FIRST LAST [--passes P] [--jobs N] [--batch N] [--keep] [--known FILE] [--write] [--kind heap] [--target win64|darwin|wasm32]

Random functions through the optimizer, the instruction selector and the register allocator together, against LLVM without
optimization. A seed is one function of nested branches and loops, or a graph of blocks that only goes forward, over variables of i8, i16, i32, i64 and double in its frame:
wrapping and checked arithmetic, compares, selects, loads and stores of a 512-byte block at every width, copies and fills by
loop and by intrinsic, early exits, tests asked again, and calls, of functions written in C that leave nothing in the registers
they may change and of functions generated before it. No result is undefined: indexes are masked, shift counts and divisors
bounded, and a double stays finite.

Each batch is one module. OPT (iyi-opt) runs the passes, CG (native_cg) makes the object; llc -O0 makes the other from the same
text in LLVM's spelling, without its combiner: LLVM 21's makes one read of bytes whose narrow index wraps between them. The C
program runs every function on the same inputs and prints a hash of its results and of the block. Exits 1 when a function
differs, and prints its seed.

With --known the other side is FILE, which holds what LLVM's build printed, and LLC is not run: a host needs no LLVM. The file
names the text it was made from; --write makes it.

With --kind heap the functions allocate too, and the runtime beside them is native_heap_flow.py's. With --kind rule they are made of
the code the optimizer's and the back end's rules look for (native_rule_flow.py), with --kind loop of walks over arrays
(native_loop_flow.py), with --kind widen of packed loops that sum numbers extended to twice their width (native_widen_flow.py),
with --kind int of the integer rules' own (native_int_flow.py), with --kind float of what doubles and floats go through
(native_float_flow.py), with --kind field of what is read again and of loops of a few turns (native_field_flow.py), with
--kind rare of loops with ways they seldom take (native_rare_flow.py).

With --target win64 the back end writes x86_64 Windows code, which native_win64_loader.c runs on Linux: the calls between C and the
functions are Windows', and the registers that convention keeps are checked. --target darwin is for a Mac with arm64 and --known.
With --target wasm32 the object is a relocatable module, WASI_SDK_PATH's clang compiles the C and links, and node runs the program;
--simd lets the back end use the vectors of simd128.
"""
import collections
import concurrent.futures
import hashlib
import os
import random
import re
import subprocess
import sys
import threading
from pathlib import Path

TARGETS = {
    "linux": """target triple = "x86_64-unknown-linux-gnu"
target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
""",
    "win64": """target triple = "x86_64-pc-windows-msvc"
target datalayout = "e-m:w-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"
""",
    "darwin": """target triple = "aarch64-apple-darwin"
target datalayout = "e-m:o-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-n32:64-S128-Fn32"
""",
    "wasm32": """target triple = "wasm32-unknown-wasi"
target datalayout = "e-m:e-p:32:32-p10:8:8-p20:8:8-i64:64-i128:128-n32:64-S128-ni:1:10:20"
""",
}
HEADER = """; iyi-ir 1
source_filename = "code"
""" + TARGETS["linux"] + """declare external i64 @mix(i64, i64)
declare external double @mixd(double, i64)
declare external void @poke(ptr, i64)
"""
SIGNATURE = "i64, i64, i32, i32, double, ptr"
INTS = [8, 16, 32, 64]
BLOCK = 512
OUT_OF_TIME = "signal 26"  # LLVM's own build took longer than a function may: nothing to compare with
C = r"""
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <stdlib.h>
#ifdef __wasm__
#define SPOIL (void)0
#define LEVEL (void)0
/* The host calls each function, and catches what one threw to end it (bench/lib/native_flow_wasm.mjs). */
int64_t guarded(void const *f, int64_t a, int64_t b, int32_t c, int32_t d, double g, uint8_t *m) __attribute__((import_module("host"), import_name("guarded")));
#else
/* A function is entered with the stack at a multiple of 16, the return address and the frame pointer pushed. */
#include <signal.h>
#include <sys/time.h>
#define LEVEL ((uintptr_t)__builtin_frame_address(0) & 15 ? abort() : (void)0)
#endif
#if defined(__wasm__)
#elif defined(__aarch64__)
#define SPOIL __asm__ volatile("mov x1,#-3\nmov x2,x1\nmov x3,x1\nmov x4,x1\nmov x5,x1\nmov x6,x1\nmov x7,x1\nmov x8,x1\nmov x9,x1\nmov x10,x1\nmov x11,x1\nmov x12,x1\nmov x13,x1\nmov x14,x1\nmov x15,x1\nmov x16,x1\nmov x17,x1\n" \
  "fmov d0,x1\nfmov d1,x1\nfmov d2,x1\nfmov d3,x1\nfmov d4,x1\nfmov d5,x1\nfmov d6,x1\nfmov d7,x1\nfmov d16,x1\nfmov d17,x1\nfmov d18,x1\nfmov d19,x1\nfmov d20,x1\nfmov d21,x1\nfmov d22,x1\nfmov d23,x1\n" \
  "fmov d24,x1\nfmov d25,x1\nfmov d26,x1\nfmov d27,x1\nfmov d28,x1\nfmov d29,x1\nfmov d30,x1\nfmov d31,x1" \
  ::: "x1","x2","x3","x4","x5","x6","x7","x8","x9","x10","x11","x12","x13","x14","x15","x16","x17","v0","v1","v2","v3","v4","v5","v6","v7","v16","v17","v18","v19","v20","v21","v22","v23","v24","v25","v26","v27","v28","v29","v30","v31","cc","memory")
#else
#define SPOIL __asm__ volatile("mov $-3,%%rcx; mov %%rcx,%%rdx; mov %%rcx,%%rsi; mov %%rcx,%%rdi; mov %%rcx,%%r8; mov %%rcx,%%r9; mov %%rcx,%%r10; mov %%rcx,%%r11;" \
  "movq %%rcx,%%xmm0; movq %%rcx,%%xmm1; movq %%rcx,%%xmm2; movq %%rcx,%%xmm3; movq %%rcx,%%xmm4; movq %%rcx,%%xmm5; movq %%rcx,%%xmm6; movq %%rcx,%%xmm7; movq %%rcx,%%xmm8;" \
  "movq %%rcx,%%xmm9; movq %%rcx,%%xmm10; movq %%rcx,%%xmm11; movq %%rcx,%%xmm12; movq %%rcx,%%xmm13; movq %%rcx,%%xmm14; movq %%rcx,%%xmm15" \
  ::: "rcx","rdx","rsi","rdi","r8","r9","r10","r11","xmm0","xmm1","xmm2","xmm3","xmm4","xmm5","xmm6","xmm7","xmm8","xmm9","xmm10","xmm11","xmm12","xmm13","xmm14","xmm15","cc","memory")
#endif
#ifdef WIN64ABI
#define ABI __attribute__((ms_abi))
#else
#define ABI
#endif
#ifdef HELPERS
int64_t ABI mix(int64_t a, int64_t b) { uint64_t r = ((uint64_t)a ^ 0x9e3779b97f4a7c15u) * 0xff51afd7ed558ccdu + ((uint64_t)b << 7 | (uint64_t)b >> 57); LEVEL; SPOIL; return (int64_t)r; }
double ABI mixd(double a, int64_t b) { double r = a * 0.25 + (double)(b & 1023); double volatile kept = r; LEVEL; SPOIL; return kept; }
#ifndef __wasm__ /* there the port's own object has them */
/* What the port calls for a long copy or fill. A copy's ranges are apart by contract. */
void ABI __iyi_native_memcpy(uint8_t *to, const uint8_t *from, uint64_t n) { if (to < from + n && from < to + n) abort(); for (uint64_t k = 0; k < n; k++) ((volatile uint8_t *)to)[k] = from[k]; LEVEL; SPOIL; }
void ABI __iyi_native_memmove(uint8_t *to, const uint8_t *from, uint64_t n) { memmove(to, from, n); LEVEL; SPOIL; }
void ABI __iyi_native_memset(uint8_t *to, int64_t v, uint64_t n) { for (uint64_t k = 0; k < n; k++) ((volatile uint8_t *)to)[k] = (uint8_t)v; LEVEL; SPOIL; }
#endif
void ABI poke(uint8_t *m, int64_t at) { m[at & 511] ^= 0x5a; m[(at * 7) & 511] += 3; LEVEL; SPOIL; }
#else
#ifdef WIN64ABI
typedef int64_t (*fn)(void);
extern fn table[];
extern char const object_path[];
void load_program(char const *path);
int64_t win64_checked(fn f, int64_t a, int64_t b, int32_t c, int32_t d, double g, uint8_t *m, void (*wrong)(char const *));
static void wrong(char const *what);
#define RUN(f, a, b, c, d, g, m) win64_checked(f, a, b, c, d, g, m, wrong)
#else
typedef int64_t (*fn)(int64_t, int64_t, int32_t, int32_t, double, uint8_t *);
extern fn const table[];
#ifdef __wasm__
#define RUN(f, a, b, c, d, g, m) guarded(f, a, b, c, d, g, m)
#else
#define RUN(f, a, b, c, d, g, m) f(a, b, c, d, g, m)
#endif
#endif
extern int const count_of, first;
static int at;
#ifndef __wasm__
static void died(int s) { printf("%d signal %d\n", first + at, s); fflush(stdout); _exit(3); }
#endif
#ifdef WIN64ABI
static void wrong(char const *what) { printf("%d %s\n", first + at, what); fflush(stdout); _exit(3); }
#endif
int main(int argc, char **argv) {
  static uint8_t block[1024] __attribute__((aligned(16)));
  int only = argc > 1 ? atoi(argv[1]) - first : -1;
#ifndef __wasm__
  signal(SIGSEGV, died); signal(SIGILL, died); signal(SIGFPE, died); signal(SIGVTALRM, died); signal(SIGBUS, died); signal(SIGTRAP, died); signal(SIGABRT, died);
#endif
#ifdef WIN64ABI
  load_program(object_path);
#endif
  for (at = 0; at < count_of; at++) {
    if (only >= 0 && only != at) continue;
#ifdef __wasm__
    int endless = 0; /* no timer ends a function here: those known to have no end are named behind a 0 */
    for (int k = 2; k < argc; k++) endless |= atoi(argv[k]) == first + at;
    if (endless) continue;
#endif
    uint64_t h = 1469598103934665603u, x = 88172645463325252u + first + at;
#ifndef __wasm__
    setitimer(ITIMER_VIRTUAL, &(struct itimerval){{0, 0}, {20, 0}}, 0); /* of its own time: a busy host is no fault */
#endif
    for (int turn = 0; turn < 12; turn++) {
#define NEXT (x ^= x << 13, x ^= x >> 7, x ^= x << 17)
      for (int k = 0; k < 1024; k += 8) { uint64_t v = NEXT; if (turn & 1) v &= 0x0303030303030303u; memcpy(block + k, &v, 8); }
      int64_t a = NEXT, b = NEXT; int32_t c = NEXT, d = NEXT; double g = (double)(int32_t)NEXT / 8;
      if (turn % 3 == 1) { a = a % 24 - 4; b = b % 12; c = c % 30; d = d % 9 - 2; g = (double)(d * 3); }
      if (turn == 5) { a = INT64_MAX; b = INT64_MIN; c = INT32_MAX; d = INT32_MIN; }
      uint64_t r = RUN(table[at], a, b, c, d, g, block + 256);
      h = (h ^ r) * 1099511628211u;
      for (int k = 0; k < 1024; k += 8) { uint64_t v; memcpy(&v, block + k, 8); h = (h ^ v) * 1099511628211u; }
    }
    printf("%d %016llx\n", first + at, (unsigned long long)h);
#ifdef __wasm__
    fflush(stdout); /* a trap ends the program there and then */
#endif
  }
  return 0;
}
#endif
"""


SHUFFLED = 100000


class Function:
    """One function: its text, and whether it calls another generated one."""

    # Whether the blocks behind the first may stand in any order, as a front end may lay them. The seeds before SHUFFLED are held to
    # files of known answers, whose texts have the blocks in the order the program goes.
    shuffle = False

    def __init__(self, seed, callees):
        self.rng, self.seed, self.callees = random.Random(seed), seed, callees
        self.lines, self.slots, self.names, self.labels = [], [], 0, 0
        self.loops, self.calls, self.budget = [], False, self.rng.choice([6, 12, 20, 34])
        self.big = self.rng.random() < .3
        if self.rng.random() < .15:
            self.tiny()
        else:
            self.build()

    def fresh(self):
        self.names += 1
        return f"%v{self.names}"

    def label(self):
        self.labels += 1
        return f"l{self.labels}"

    def emit(self, text):
        self.lines.append("  " + text)

    def make(self, text):
        v = self.fresh()
        self.emit(f"{v} = {text}")
        return v

    def start(self, label):
        self.lines.append(f"{label}:")

    def jump(self, label):
        self.emit(f"br label %{label}")

    # Values

    def slot(self, kind):
        return self.rng.choice([s for s, k in self.slots if k == kind])

    def variable(self, kind):
        return self.make(f"load {kind}, ptr {self.slot(kind)}, align {max(1, bits(kind) // 8)}")

    def constant(self, kind):
        n = int(kind[1:])
        value = self.rng.choice([0, 1, -1, 2, 3, 7, 8, 63, 64, 127, 128, 255, 256, 1000, 32767, 65535, 65536, 2147483647, 4294967295, self.rng.getrandbits(63), -self.rng.randint(1, 300), self.rng.randint(0, 40)])
        value &= (1 << n) - 1
        return str(value - (1 << n) if value >> (n - 1) else value)

    def integer(self, n, depth=2):
        kind, rng = f"i{n}", self.rng
        roll = rng.random()
        if depth <= 0 or roll < .25:
            return self.variable(kind) if rng.random() < .75 else self.constant(kind)
        if roll < .55:
            return self.make(f"{rng.choice(['add', 'add', 'sub', 'mul', 'and', 'or', 'xor'])} {kind} {self.integer(n, depth - 1)}, {self.integer(n, depth - 1)}")
        if roll < .63:
            count = str(rng.randrange(n)) if rng.random() < .6 else self.make(f"and {kind} {self.integer(n, depth - 1)}, {n - 1}")
            return self.make(f"{rng.choice(['shl', 'lshr', 'ashr'])} {kind} {self.integer(n, depth - 1)}, {count}")
        if roll < .68:
            by = str(rng.choice([2, 3, 4, 5, 7, 8, 10, 16, 64, 100] + [6, 9, 11, 25, 60, 641, 1000, 3600, 139968, 1000000007, 2147483647] * (n >= 32))) if rng.random() < .7 else self.make(f"or {kind} {self.make(f'and {kind} {self.integer(n, depth - 1)}, 63')}, 1")
            x = self.integer(n, depth - 1)
            if rng.random() < .4:  # a value of a known range, whose quotient takes no more than a product
                x = self.make(f"and {kind} {x}, {rng.choice([1, 15, 255, 1000, 65535, 2147483647, 4294967295, 8589934591]) & ((1 << (n - 1)) - 1)}")
                if rng.random() < .4:
                    x = self.make(f"sub {kind} {x}, {rng.choice([1, 100, 127])}")
            return self.make(f"{rng.choice(['udiv', 'urem', 'sdiv', 'srem'])} {kind} {x}, {by}")
        if roll < .78:
            other = rng.choice([m for m in INTS if m != n])
            v = self.integer(other, depth - 1)
            return self.make(f"trunc i{other} {v} to {kind}" if other > n else f"{rng.choice(['sext', 'zext'])} i{other} {v} to {kind}")
        if roll < .84:
            return self.make(f"select i1 {self.truth()}, {kind} {self.integer(n, depth - 1)}, {kind} {self.integer(n, depth - 1)}")
        if roll < .88:
            return self.make(f"zext i1 {self.truth()} to {kind}")
        if roll < .96 or n != 64:
            return self.make(f"load {kind}, ptr {self.address(n)}, align 1")
        return self.make(f"fptosi double {self.double(depth - 1)} to i64")

    def double(self, depth=1):
        roll = self.rng.random()
        if depth <= 0 or roll < .4:
            return self.variable("double")
        if roll < .8:
            v = self.make(f"{self.rng.choice(['fadd', 'fsub', 'fmul'])} double {self.double(depth - 1)}, {self.double(depth - 1)}")
            return self.bounded(v)
        n = self.rng.choice([8, 32, 64])
        return self.bounded(self.make(f"sitofp i{n} {self.integer(n, depth - 1)} to double"))

    def bounded(self, v):
        """The value, or 1.5 where it is not a number of a middling size."""
        low = self.make(f"fcmp ogt double {v}, -1.0e+15")
        high = self.make(f"fcmp olt double {v}, 1.0e+15")
        return self.make(f"select i1 {self.make(f'and i1 {low}, {high}')}, double {v}, double 1.5")

    def truth(self):
        roll = self.rng.random()
        if roll < .3:
            return self.make(f"load i1, ptr {self.rng.choice(self.flags)}, align 1")
        if roll < .4:
            return self.make(f"fcmp {self.rng.choice(['oeq', 'une', 'olt', 'ole', 'ogt', 'oge', 'ult', 'uge'])} double {self.variable('double')}, {self.double(1)}")
        n = self.rng.choice(INTS)
        if roll < .52:
            mask = self.make(f"""shl i{n} 1, {self.make(f"and i{n} {self.variable(f'i{n}')}, {n - 1}")}""")
            return self.make(f"""icmp {self.rng.choice(["eq", "ne"])} i{n} {self.make(f"and i{n} {self.variable(f'i{n}')}, {mask}")}, 0""")
        order = self.rng.choice(["eq", "ne", "ult", "ule", "ugt", "uge", "slt", "sle", "sgt", "sge"])
        return self.make(f"icmp {order} i{n} {self.integer(n, 1)}, {self.integer(n, 1)}")

    def address(self, n):
        """An address in the block for a value of n bits: a masked index scaled by its width, and sometimes a distance."""
        rng, size = self.rng, n // 8
        if rng.random() < .3:
            return self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, BLOCK - 8)}")
        limit = (BLOCK // size) // 2 - 1
        index = self.make(f"and i64 {self.integer(64, 0)}, {limit}") if rng.random() < .5 else \
            self.make(f"sext i32 {self.make(f'and i32 {self.integer(32, 0)}, {limit}')} to i64")
        at = self.make(f"getelementptr inbounds i{n}, ptr %m, i64 {index}")
        return self.make(f"getelementptr inbounds i{n}, ptr {at}, i64 {rng.randrange(1, limit)}") if rng.random() < .35 else at

    # Statements

    def assign(self, kind=None):
        kind = kind or self.rng.choice(["i8", "i16", "i32", "i32", "i64", "i64", "double"])
        v = self.double(2) if kind == "double" else self.integer(int(kind[1:]), 3)
        self.emit(f"store {kind} {v}, ptr {self.slot(kind)}, align {max(1, bits(kind) // 8)}")

    def statement(self, depth):
        self.budget -= 1
        rng = self.rng
        roll = rng.random()
        if roll < .24 or self.budget <= 0:
            self.assign()
        elif roll < .34:
            n = rng.choice(INTS)
            if rng.random() < .5:
                at = self.address(n)
                old = self.make(f"load i{n}, ptr {at}, align 1")
                v = self.make(f"{rng.choice(['add', 'sub', 'xor', 'or', 'and'])} i{n} {old}, {self.integer(n, 1)}")
                self.emit(f"store i{n} {v}, ptr {at}, align 1")
                if rng.random() < .3:
                    self.emit(f"store i{n} {v}, ptr {self.slot(f'i{n}')}, align {n // 8}")
            else:
                self.emit(f"store i{n} {self.integer(n, 2)}, ptr {self.address(n)}, align 1")
        elif roll < .39:
            self.emit(f"store i1 {self.truth()}, ptr {rng.choice(self.flags)}, align 1")
        elif roll < .47:
            self.call()
        elif roll < .50:
            self.checked()
        elif roll < .54:
            rng.choice([self.count_bit, self.count_bit, self.count_bit, self.count_bit, self.local_array, self.local_array, self.twins, self.recurrence, self.recurrence])()
        elif roll < .58:
            self.block_operation()
        elif roll < .64 and depth < 3:
            self.move_loop()
        elif roll < .68 and depth < 4:
            self.range_test(depth)
        elif roll < .72 and depth < 3:
            self.scan()
        elif roll < .74 and depth < 4:
            self.one_of(depth)
        elif roll < .76 and self.loops and rng.random() < .8:
            self.leave_loop()
        elif roll < .80 and depth < 4:
            self.short_circuit(depth)
        elif roll < .88 and depth < 4:
            self.choice(depth)
        elif depth < 4 and len(self.loops) < 3:
            self.loop(depth)
        else:
            self.assign()

    def body(self, depth, most=4):
        for _ in range(self.rng.randint(1, most)):
            self.statement(depth)

    def choice(self, depth):
        yes, no, end = self.label(), self.label(), self.label()
        other = self.rng.random() < .55
        self.emit(f"br i1 {self.truth()}, label %{yes}, label %{no if other else end}")
        self.start(yes)
        self.body(depth + 1, 3)
        self.jump(end)
        if other:
            self.start(no)
            self.body(depth + 1, 3)
            self.jump(end)
        self.start(end)

    def short_circuit(self, depth):
        """`a && b`, `a || b` and a third behind them: a truth value kept from whichever test decided it."""
        rng, kept = self.rng, self.own_slot("i1")
        first, join, yes, end = self.truth(), self.label(), self.label(), self.label()
        for _ in range(rng.randint(1, 2)):
            more, known = self.label(), rng.random() < .5
            self.emit(f"store i1 {'true' if known else 'false'}, ptr {kept}, align 1")
            self.emit(f"br i1 {first}, label %{join if known else more}, label %{more if known else join}")
            self.start(more)
            first = self.truth()
        self.emit(f"store i1 {first}, ptr {kept}, align 1")
        self.jump(join)
        self.start(join)
        if rng.random() < .3:
            self.assign()
        self.emit(f"br i1 {self.make(f'load i1, ptr {kept}, align 1')}, label %{yes}, label %{end}")
        self.start(yes)
        self.body(depth + 1, 2)
        self.jump(end)
        self.start(end)

    def range_test(self, depth):
        n = self.rng.choice(INTS)
        x, low = self.variable(f"i{n}"), self.rng.randint(-20, 90)
        sign = self.rng.choice("su") if n > 8 or low < 0 else "u"
        if sign == "u":
            low = abs(low)
        high, more, yes, end = low + self.rng.randint(-2, 30), self.label(), self.label(), self.label()
        self.emit(f"br i1 {self.make(f'icmp {sign}ge i{n} {x}, {low}')}, label %{more}, label %{end}")
        self.start(more)
        self.emit(f"br i1 {self.make(f'icmp {sign}le i{n} {x}, {high}')}, label %{yes}, label %{end}")
        self.start(yes)
        self.body(depth + 1, 2)
        self.jump(end)
        self.start(end)

    def loop(self, depth):
        rng, n = self.rng, self.rng.choice([32, 32, 64])
        head, inner, step, end = self.label(), self.label(), self.label(), self.label()
        i = self.own_slot(f"i{n}")
        self.emit(f"store i{n} 0, ptr {i}, align {n // 8}")
        most = [11, 5, 3][len(self.loops)]
        bound = str(rng.randint(1, most)) if rng.random() < .5 else self.make(f"and i{n} {self.variable(f'i{n}')}, {[7, 7, 3][len(self.loops)]}")
        self.jump(head)
        self.start(head)
        at = self.make(f"load i{n}, ptr {i}, align {n // 8}")
        self.emit(f"""br i1 {self.make(f"icmp {rng.choice(['slt', 'slt', 'ult'])} i{n} {at}, {bound}")}, label %{inner}, label %{end}""")
        self.start(inner)
        self.loops.append((step, end))
        self.body(depth + 1, 5)
        if rng.random() < .4:
            self.emit(f"""store i{n} {self.make(f"add i{n} {self.variable(f'i{n}')}, {at}")}, ptr {self.slot(f"i{n}")}, align {n // 8}""")
        self.loops.pop()
        self.jump(step)
        self.start(step)
        now = self.make(f"load i{n}, ptr {i}, align {n // 8}")
        self.emit(f"store i{n} {self.make(f'add nsw i{n} {now}, 1')}, ptr {i}, align {n // 8}")
        self.jump(head)
        self.start(end)

    def scan(self):
        """A walk over the elements a count in the block allows, each index checked against the count read again."""
        rng, n, w = self.rng, self.rng.choice(INTS), self.rng.choice([32, 32, 64])
        head, inner, fine, out, end = [self.label() for _ in range(5)]
        i, size = self.own_slot(f"i{w}"), self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 60) * 8}")
        self.emit(f"store i{w} {self.make(f'and i{w} {self.integer(w, 1)}, 15')}, ptr {size}, align {w // 8}")
        self.emit(f"store i{w} {rng.choice(['0', '0', '1'])}, ptr {i}, align {w // 8}")
        self.jump(head)
        self.start(head)
        at = self.make(f"load i{w}, ptr {i}, align {w // 8}")
        self.emit(f"""br i1 {self.make(f"icmp slt i{w} {at}, {self.make(f'load i{w}, ptr {size}, align {w // 8}')}")}, label %{inner}, label %{end}""")
        self.start(inner)
        self.emit(f"""br i1 {self.make(f"icmp ult i{w} {at}, {self.make(f'load i{w}, ptr {size}, align {w // 8}')}")}, label %{fine}, label %{out}""")
        self.start(out)
        self.emit("ret i64 -7")
        self.start(fine)
        index = self.make(f"and i64 {self.make(f'sext i32 {at} to i64') if w == 32 else at}, 15")
        place = self.make(f"getelementptr inbounds i{n}, ptr %m, i64 {self.make(f'add i64 {index}, {rng.randrange(0, 33)}')}")
        v, total = self.make(f"load i{n}, ptr {place}, align 1"), self.slot(f"i{n}")
        self.emit(f"""store i{n} {self.make(f"{rng.choice(['add', 'xor', 'sub'])} i{n} {self.make(f'load i{n}, ptr {total}, align {n // 8}')}, {v}")}, ptr {total}, align {n // 8}""")
        if rng.random() < .5:
            self.emit(f"store i{n} {self.make(f'add i{n} {v}, {rng.randint(1, 9)}')}, ptr {place}, align 1")
        self.loops.append((head + "s", end))
        if rng.random() < .4:
            self.leave_loop()
        self.loops.pop()
        self.jump(head + "s")
        self.start(head + "s")
        self.emit(f"store i{w} {self.make(f'add nsw i{w} {at}, 1')}, ptr {i}, align {w // 8}")
        self.jump(head)
        self.start(end)

    def one_of(self, depth):
        """One value compared with constant after constant."""
        rng, n, end = self.rng, self.rng.choice(INTS), self.label()
        x = self.make(f"and i{n} {self.variable(f'i{n}')}, {rng.choice([7, 15, 127])}")
        for value in rng.sample(range(-1, 12), rng.randint(2, 7)):
            yes, no = self.label(), self.label()
            self.emit(f"br i1 {self.make(f'icmp eq i{n} {x}, {value}')}, label %{yes}, label %{no}")
            self.start(yes)
            self.assign()
            self.jump(end if rng.random() < .8 else no)
            self.start(no)
        self.jump(end)
        self.start(end)

    def recurrence(self):
        """A value each turn makes anew from itself, `x = (x * a + b) % m`, and an index of the block made of it."""
        rng, n = self.rng, self.rng.choice([32, 32, 64])
        kind, x, i = f"i{n}", self.own_slot(f"i{n}"), self.own_slot("i32")
        by, times, plus = rng.choice([7, 100, 1009, 139968, 1 << 12]), rng.choice([1, 3, 3877, 65537, -5]), rng.choice([0, 1, 29573, -40])
        head, inner, end = self.label(), self.label(), self.label()
        self.emit(f"store {kind} {rng.choice(['0', '42', '-3', self.make(f'and {kind} {self.variable(kind)}, 63')])}, ptr {x}, align {n // 8}")
        self.emit(f"store i32 0, ptr {i}, align 4")
        self.jump(head)
        self.start(head)
        at = self.make(f"load i32, ptr {i}, align 4")
        self.emit(f"br i1 {self.make(f'icmp slt i32 {at}, {rng.randint(2, 9)}')}, label %{inner}, label %{end}")
        self.start(inner)
        v = self.make(f"load {kind}, ptr {x}, align {n // 8}")
        for op, name, other in (("mul", "smul", times), ("add", "sadd", plus)):
            if rng.random() < .3:
                v = self.make(f"{op} {kind} {v}, {other}")
                continue
            pair = self.make(f"intrinsic llvm.{name}.with.overflow.{kind}({kind} {v}, {kind} {other})")
            v, over = self.make(f"extractvalue {{ {kind}, i1 }} {pair}, 0"), self.make(f"extractvalue {{ {kind}, i1 }} {pair}, 1")
            bad, fine = self.label(), self.label()
            self.emit(f"br i1 {over}, label %{bad}, label %{fine}")
            self.start(bad)
            self.emit("ret i64 -11")
            self.start(fine)
        v = self.make(f"{rng.choice(['srem', 'srem', 'srem', 'urem'])} {kind} {v}, {by}")
        self.emit(f"store {kind} {v}, ptr {x}, align {n // 8}")
        low, small, bad, fine = self.make(f"icmp sge {kind} {v}, 0"), self.make(f"icmp slt {kind} {v}, {by}"), self.label(), self.label()
        self.emit(f"br i1 {self.make(f'and i1 {low}, {small}')}, label %{fine}, label %{bad}")
        self.start(bad)
        self.assign()
        self.emit("ret i64 -12")
        self.start(fine)
        index = self.make(f"and {kind} {self.make(f'udiv {kind} {v}, {rng.choice([1, 3, 10])}')}, {BLOCK - 8}")
        place = self.make(f"getelementptr inbounds i8, ptr %m, i64 {self.make(f'zext i32 {index} to i64') if n == 32 else index}")
        self.emit(f"""store i32 {self.make(f"add i32 {self.make(f'load i32, ptr {place}, align 1')}, {at}")}, ptr {place}, align 1""")
        self.emit(f"store i32 {self.make(f'add nsw i32 {at}, 1')}, ptr {i}, align 4")
        self.jump(head)
        self.start(end)
        self.emit(f"store {kind} {self.make(f'load {kind}, ptr {x}, align {n // 8}')}, ptr {self.slot(kind)}, align {n // 8}")

    def twins(self):
        """One array of the frame copied over another, one of the two written behind that or not, and an element of each read by an
        index that counts from the end when it is below zero."""
        rng, count = self.rng, self.rng.choice([3, 4, 24, 48])
        kind = f"[{count} x i32]"
        first, second = self.own_slot(kind), self.own_slot(kind)
        if rng.random() < .5:
            self.emit(f"intrinsic llvm.memset.p0.i64(ptr {first}, i8 {rng.choice([0, 1])}, i64 {4 * count}, i1 false)")
        else:
            self.emit(f"intrinsic llvm.memcpy.p0.p0.i64(ptr {first}, ptr %m, i64 {4 * count}, i1 false)")
        size = 4 * count if rng.random() < .8 else 4 * rng.randint(1, count)
        if size < 4 * count or rng.random() < .3:
            self.emit(f"intrinsic llvm.memcpy.p0.p0.i64(ptr {second}, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 64')}, i64 {4 * count}, i1 false)")
        for one in [first] * rng.randint(0, 2):
            self.emit(f"store i32 {self.integer(32, 1)}, ptr {self.element(one, count)}, align 4")
        self.emit(f"intrinsic llvm.{rng.choice(['memcpy', 'memmove'])}.p0.p0.i64(ptr {second}, ptr {first}, i64 {size}, i1 false)")
        for one in rng.sample([first, second], rng.randint(0, 2)):
            self.emit(f"store i32 {self.integer(32, 1)}, ptr {self.element(one, count)}, align 4")
        for one in rng.choice([[second], [second, second], [first, second]]):
            v = self.make(f"load i32, ptr {self.element(one, count)}, align 4")
            slot = self.slot("i32")
            self.emit(f"""store i32 {self.make(f"xor i32 {self.make(f'load i32, ptr {slot}, align 4')}, {v}")}, ptr {slot}, align 4""")

    def element(self, array, count):
        """The address of an element of a frame array, the index checked as the library checks one."""
        rng = self.rng
        x = self.make(f"srem i32 {self.variable('i32')}, {count}") if rng.random() < .7 else str(rng.randrange(-count, count))
        wide = self.make(f"sext i32 {x} to i64")
        kept = self.own_slot("i64")
        self.emit(f"store i64 {wide}, ptr {kept}, align 8")
        below, on, out, fits, bad, fine = [self.label() for _ in range(6)]
        self.emit(f"br i1 {self.make(f'icmp slt i64 {wide}, 0')}, label %{below}, label %{on}")
        self.start(below)
        self.emit(f"store i64 {self.make(f'add nsw i64 {wide}, {count}')}, ptr {kept}, align 8")
        self.jump(on)
        self.start(on)
        at = self.make(f"load i64, ptr {kept}, align 8")
        self.emit(f"br i1 {self.make(f'icmp ule i64 {at}, {count - 1}')}, label %{fits}, label %{out}")
        self.start(out)
        self.emit("ret i64 -13")
        self.start(fits)
        narrow = self.make(f"trunc i64 {at} to i32")
        again = self.make(f"sext i32 {narrow} to i64")
        self.emit(f"br i1 {self.make(f'icmp ne i64 {at}, {again}')}, label %{bad}, label %{fine}")
        self.start(bad)
        self.emit("ret i64 -14")
        self.start(fine)
        return self.make(f"getelementptr inbounds i32, ptr {self.make(f'getelementptr inbounds [{count} x i32], ptr {array}, i32 0, i32 0')}, i64 {again}")

    def leave_loop(self):
        on = self.label()
        self.emit(f"br i1 {self.truth()}, label %{self.rng.choice(self.rng.choice(self.loops[-2:]))}, label %{on}")
        self.start(on)

    def checked(self):
        """An operation whose overflow leaves the function, or picks another way."""
        rng, n = self.rng, self.rng.choice([32, 32, 64, 64, 8, 16])
        name = rng.choice(["sadd", "uadd", "ssub", "usub", "smul", "umul"] if n >= 32 else ["sadd", "uadd", "ssub", "usub"])
        pair = self.make(f"intrinsic llvm.{name}.with.overflow.i{n}(i{n} {self.integer(n, 1)}, i{n} {self.integer(n, 1)})")
        value, over = self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 0"), self.make(f"extractvalue {{ i{n}, i1 }} {pair}, 1")
        bad, fine = self.label(), self.label()
        self.emit(f"br i1 {over}, label %{bad}, label %{fine}")
        self.start(bad)
        if rng.random() < .3:
            self.emit(f"ret i64 {self.variable('i64')}")
        else:
            self.assign()
            self.jump(fine)
        self.start(fine)
        self.emit(f"store i{n} {value}, ptr {self.slot(f'i{n}')}, align {n // 8}")

    def count_bit(self):
        """A checked step of one that a bit test picks."""
        rng, n = self.rng, self.rng.choice([32, 64])
        kind, where = f"i{n}", self.slot(f"i{n}")
        x, m = self.variable(kind), str(1 << rng.randrange(n - 1))
        if rng.random() < .4:
            m = self.make(f"shl {kind} 1, {self.make(f'and {kind} {self.variable(kind)}, {n - 1}')}")
        cond = self.make(f"icmp {rng.choice(['eq', 'ne'])} {kind} {self.make(f'and {kind} {x}, {m}')}, 0")
        yes, no, fine, over, end = [self.label() for _ in range(5)]
        self.emit(f"br i1 {cond}, label %{yes}, label %{no}")
        self.start(yes)
        value = self.make(f"load {kind}, ptr {where}, align {n // 8}")
        pair = self.make(f"intrinsic llvm.{rng.choice(['sadd', 'ssub', 'uadd', 'usub'])}.with.overflow.{kind}({kind} {value}, {kind} 1)")
        result, flag = self.make(f"extractvalue {{ {kind}, i1 }} {pair}, 0"), self.make(f"extractvalue {{ {kind}, i1 }} {pair}, 1")
        self.emit(f"br i1 {self.make(f'intrinsic llvm.expect.i1(i1 {flag}, i1 false)')}, label %{over}, label %{fine}")
        self.start(over)
        self.emit("ret i64 -9")
        self.start(fine)
        self.emit(f"store {kind} {result}, ptr {where}, align {n // 8}")
        self.jump(end)
        self.start(no)
        self.jump(end)
        self.start(end)

    def local_array(self):
        """Eight elements in the frame, filled, written and read through an index that is not known."""
        rng, n = self.rng, self.rng.choice(INTS)
        name = self.own_slot(f"[8 x i{n}]")
        self.emit(f"intrinsic llvm.memset.p0.i64(ptr {name}, i8 {rng.choice([0, 0, 3])}, i64 {n}, i1 false)")
        for _ in range(rng.randint(1, 3)):
            at = self.make(f"getelementptr inbounds i{n}, ptr {name}, i64 {self.make(f'and i64 {self.integer(64, 1)}, 7')}")
            if rng.random() < .5:
                self.emit(f"store i{n} {self.integer(n, 1)}, ptr {at}, align {n // 8}")
        at = self.make(f"getelementptr inbounds i{n}, ptr {name}, i64 {self.make(f'and i64 {self.integer(64, 1)}, 7')}")
        self.emit(f"store i{n} {self.make(f'load i{n}, ptr {at}, align {n // 8}')}, ptr {self.slot(f'i{n}')}, align {n // 8}")

    def call(self):
        rng = self.rng
        roll = rng.random()
        if roll < .4:
            v = self.make(f"call i64 (i64, i64) @mix(i64 {self.integer(64, 1)}, i64 {self.integer(64, 1)})")
            self.emit(f"store i64 {v}, ptr {self.slot('i64')}, align 8")
        elif roll < .55:
            v = self.bounded(self.make(f"call double (double, i64) @mixd(double {self.double(1)}, i64 {self.integer(64, 0)})"))
            self.emit(f"store double {v}, ptr {self.slot('double')}, align 8")
        elif roll < .7 or self.loops or not self.callees:
            self.emit(f"call void (ptr, i64) @poke(ptr %m, i64 {self.integer(64, 1)})")
        else:
            self.calls = True
            callee = rng.choice(self.callees)
            arguments = f"i64 {self.integer(64, 1)}, i64 {self.integer(64, 0)}, i32 {self.integer(32, 1)}, i32 {self.integer(32, 0)}, double {self.double(0)}, ptr %m"
            v = self.make(f"call i64 ({SIGNATURE}) @f{callee}({arguments})")
            self.emit(f"store i64 {v}, ptr {self.slot('i64')}, align 8")

    def block_operation(self):
        size = self.rng.choice([1, 7, 8, 12, 16, 24, 31, 32, 48, 64, 72, 100, 128, 200])
        here = self.make(f"getelementptr inbounds i8, ptr %m, i64 {self.rng.randrange(0, 256 - size + 1)}")
        if self.rng.random() < .5:
            there = self.make(f"getelementptr inbounds i8, ptr %m, i64 {256 + self.rng.randrange(0, 256 - size + 1)}")
            pair = [here, there]
            self.rng.shuffle(pair)
            self.emit(f"intrinsic llvm.memcpy.p0.p0.i64(ptr {pair[0]}, ptr {pair[1]}, i64 {size}, i1 false)")
        else:
            self.emit(f"intrinsic llvm.memset.p0.i64(ptr {here}, i8 {self.rng.choice([0, 0, 0, 255, 7])}, i64 {size}, i1 false)")

    def move_loop(self):
        """A copy or a fill of elements, one a turn; the ranges of a copy may meet."""
        rng, n, w = self.rng, self.rng.choice(INTS), self.rng.choice([32, 64])
        head, inner, end = self.label(), self.label(), self.label()
        i = self.own_slot(f"i{w}")
        self.emit(f"store i{w} 0, ptr {i}, align {w // 8}")
        bound = self.make(f"and i{w} {self.integer(w, 1)}, {rng.choice([7, 15, 31])}")
        source = self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 256)}")
        dest = self.make(f"getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 256)}")
        fill = None if rng.random() < .6 else rng.choice(["0", "-1", self.variable(f"i{n}")])
        self.jump(head)
        self.start(head)
        at = self.make(f"load i{w}, ptr {i}, align {w // 8}")
        self.emit(f"""br i1 {self.make(f"icmp {rng.choice(['slt', 'ult'])} i{w} {at}, {bound}")}, label %{inner}, label %{end}""")
        self.start(inner)
        index = self.make(f"sext i32 {at} to i64") if w == 32 else at
        v = fill or self.make(f"load i{n}, ptr {self.make(f'getelementptr inbounds i{n}, ptr {source}, i64 {index}')}, align 1")
        self.emit(f"store i{n} {v}, ptr {self.make(f'getelementptr inbounds i{n}, ptr {dest}, i64 {index}')}, align 1")
        self.emit(f"store i{w} {self.make(f'add nsw i{w} {at}, 1')}, ptr {i}, align {w // 8}")
        self.jump(head)
        self.start(end)

    def graph(self):
        """Blocks that branch to any block after them, on a few truth values asked again and again or on compares of one value."""
        rng = self.rng
        self.asked = [self.make(f"load i1, ptr {name}, align 1") for name in self.flags] if rng.random() < .7 else []
        one = self.variable("i32")
        names = [self.label() for _ in range(rng.randint(5, 12))]
        self.jump(names[0])
        for k, name in enumerate(names[:-1]):
            self.start(name)
            for _ in range(rng.choice([0, 0, 1, 1, 2])):
                self.statement(3) if rng.random() < .5 else self.assign()
            ways = [names[min(len(names) - 1, k + 1 + int(rng.expovariate(.8)))] for _ in range(2)]
            roll = rng.random()
            if roll < .25 or ways[0] == ways[1]:
                self.jump(ways[0])
            else:
                cond = rng.choice(self.asked) if self.asked and roll < .8 else self.make(f"icmp {rng.choice(['sge', 'sle', 'uge', 'ule', 'slt', 'sgt'])} i32 {one}, {rng.randint(-6, 20)}")
                self.emit(f"br i1 {cond}, label %{ways[0]}, label %{ways[1]}")
        self.start(names[-1])

    def own_slot(self, kind):
        """A slot no other statement writes."""
        name = f"%own{len(self.allocas)}"
        self.allocas.append((name, kind))
        return name

    def tiny(self):
        """A few operations on the parameters: what a caller takes in line."""
        self.allocas, self.flags, rng = [], [], self.rng
        x = self.make(f"{rng.choice(['add', 'xor', 'mul'])} i64 %a, {rng.choice(['%b', '7', '-3'])}")
        y = self.make("sext i32 %c to i64")
        self.emit(f"""br i1 {self.make(f"icmp {rng.choice(['slt', 'ult', 'eq'])} i32 %d, {rng.randint(0, 9)}")}, label %yes, label %no""")
        self.start("yes")
        if rng.random() < .5:
            self.emit(f"store i64 {x}, ptr {self.make(f'getelementptr inbounds i8, ptr %m, i64 {rng.randrange(0, 64) * 8}')}, align 1")
        self.emit(f"ret i64 {self.make(f'add i64 {x}, {y}')}")
        self.start("no")
        self.emit(f"ret i64 {self.make(f'sub i64 {y}, {x}')}")

    def finish(self):
        """What a kind of function adds before its result is made."""

    def build(self):
        self.allocas, self.flags = [], []
        rng = self.rng
        for kind in ["i8", "i16", "i32", "i64", "double"]:
            for k in range(rng.randint(1, 3) + (rng.randint(2, 5) if self.big and kind in ("i64", "i32", "double") else 0)):
                self.slots.append((f"%{kind}.{k}", kind))
        for k in range(rng.randint(1, 3)):
            self.flags.append(f"%i1.{k}")
        for name, kind in self.slots:
            if kind == "double":
                v = "%g" if rng.random() < .6 else self.make("sitofp i32 %d to double")
            else:
                source, width = rng.choice([("%a", 64), ("%b", 64), ("%c", 32), ("%d", 32)])
                n = int(kind[1:])
                v = source if width == n else self.make(f"{'trunc' if width > n else 'sext'} i{width} {source} to {kind}")
                if rng.random() < .5:
                    v = self.make(f"xor {kind} {v}, {rng.randint(0, 100)}")
            self.emit(f"store {kind} {v}, ptr {name}, align {bits(kind) // 8}")
        for name in self.flags:
            self.emit(f"""store i1 {self.make(f"icmp slt i32 {rng.choice(['%c', '%d'])}, {rng.randint(-5, 20)}")}, ptr {name}, align 1""")
        if rng.random() < .45:
            self.graph()
        while self.budget > 0:
            self.statement(0)
        self.finish()
        total = self.variable("i64")
        for name, kind in self.slots:
            v = self.make(f"load {kind}, ptr {name}, align {bits(kind) // 8}")
            if kind == "double":
                v = self.make(f"bitcast double {v} to i64")
            elif kind != "i64":
                v = self.make(f"sext {kind} {v} to i64")
            total = self.make(f"xor i64 {self.make(f'mul i64 {total}, 31')}, {v}")
        self.emit(f"ret i64 {total}")

    def text(self):
        frame = [f"  {name} = alloca {kind}, align {bits(kind) // 8}" for name, kind in self.slots + self.allocas]
        frame += [f"  {name} = alloca i1, align 1" for name in self.flags]
        head = f"define external i64 @f{self.seed}(i64 %a, i64 %b, i32 %c, i32 %d, double %g, ptr %m) {{\nentry:\n"
        lines = self.lines
        if self.seed >= SHUFFLED or self.shuffle:
            starts = [0] + [k for k, line in enumerate(lines) if line.endswith(":")] + [len(lines)]
            blocks = [lines[a:b] for a, b in zip(starts, starts[1:])]
            if self.rng.random() < .5:
                rest = blocks[1:]
                self.rng.shuffle(rest)
                blocks[1:] = rest
            lines = [line for block in blocks for line in block]
        return head + "\n".join(frame + lines) + "\n}\n"


def bits(kind):
    """The width of a value of this type, or of an array's element."""
    return 64 if kind in ("double", "ptr") or kind[0] == "%" else 32 if kind == "float" else 8 if kind == "i1" else int(kind.rstrip("]").rsplit("i", 1)[1])


def module(first, last):
    leaves, parts = [], []
    for seed in range(first, last):
        made = Function(seed, leaves[-6:])
        if not made.calls:
            leaves.append(seed)
        parts.append(made.text())
    return HEADER + "\n" + "\n".join(parts)


# What a function may name outside its module, and whether it is a global.
OUTSIDE = [(name, 0) for name in ("mix", "mixd", "poke", "__iyi_native_memcpy", "__iyi_native_memmove", "__iyi_native_memset")]


def for_target(text, target):
    return text.replace(TARGETS["linux"], TARGETS[target])


def sources():
    """The C files of the program: the runner, and the functions the generated ones call."""
    return {"main": C, "helpers": "#define HELPERS\n" + C}


def llvm_text(text):
    """The same module as LLVM reads it: an intrinsic is a declared function there."""
    declared = {}

    def call(found):
        name, arguments = found[2], found[3]
        if "with.overflow" in name:
            kind = name.rsplit(".", 1)[1]
            declared[name] = f"declare {{ {kind}, i1 }} @{name}({kind}, {kind})"
            result = f"{{ {kind}, i1 }}"
        elif "memmove" in name:
            declared[name] = f"declare void @{name}(ptr, ptr, i64, i1)"
            result = "void"
        elif "expect" in name:
            declared[name] = f"declare i1 @{name}(i1, i1)"
            result = "i1"
        elif "trap" in name:
            declared[name] = f"declare void @{name}()"
            result = "void"
        elif name.endswith((".f32", ".f64")):
            result = "float" if name.endswith("32") else "double"
            declared[name] = f"declare {result} @{name}({', '.join([result] * (arguments.count(',') + 1))})"
        else:
            declared[name] = f"declare void @{name}({'ptr, ptr' if 'memcpy' in name else 'ptr, i8'}, i64, i1)"
            result = "void"
        return f"{found[1]}call {result} @{name}({arguments})"

    body = re.sub(r"(?m)^(  (?:%\S+ = )?)intrinsic (\S+?)\((.*)\)$", call, text)
    # LLVM makes `fneg (fdiv x, C)` into `fdiv x, -C`, without its combiner too, and a NaN of x then keeps the sign the negation
    # turns. A value that has been through memory it cannot see into is negated as it stands.
    body, negated = re.subn(r"(?m)^  (\S+) = fneg (\S+) (\S+)$", r"  store volatile \2 \3, ptr @negated, align 8\n  \1.kept = load volatile \2, ptr @negated, align 8\n  \1 = fneg \2 \1.kept", body)
    if negated:
        declared["negated"] = "@negated = internal global i64 0, align 8"
    body = re.sub(r"(?m)^(  \S+ = phi .*)$", lambda found: found[1].replace("label ", ""), body)
    if " atomic " in body or "atomicrmw" in body:
        body = re.sub(r"(?m)^(  (?:%\S+ = )?)(load|store) (.*), align (\d+) atomic (\w+)$", r"\1\2 atomic \3 \5, align \4", body)
        body = re.sub(r"(?m)^(  \S+ = atomicrmw .*), align (\d+) (\w+)$", r"\1 \3, align \2", body)
    if "threadlocaladdr" in body:
        body = re.sub(r"threadlocaladdr ptr (\S+)", r"call ptr @llvm.threadlocal.address.p0(ptr \1)", body)
        declared["threadlocal"] = "declare ptr @llvm.threadlocal.address.p0(ptr)"
    body = body.replace("@memcpy(", "@word_copy(")  # llc's own calls of memcpy would land in it
    body = re.sub(r"(byval\(\S+\)) ptr", r"ptr \1", body)
    body = body.replace(" iyicc ", " ").replace("volatile load", "load volatile").replace("call i64 (ptr) asm", "call i64 asm")
    return body.replace("declare external", "declare").replace("define external", "define") + "\n" + "\n".join(declared.values()) + "\n"


def run(command, limit=300, environment=None):
    return subprocess.run([str(c) for c in command], capture_output=True, text=True, errors="replace", timeout=limit, env={**os.environ, **(environment or {})})


def run_wasm(command, limit):
    """What a module prints until it ends or its time does, and how it ended: its status, or None where time did it. The two are
    kept apart: a function LLVM's build is out of time for is compared with nothing, one that traps is."""
    try:
        made = run(command, limit)
        return made.stdout, made.returncode
    except subprocess.TimeoutExpired as late:
        return (late.stdout if isinstance(late.stdout, str) else (late.stdout or b"").decode(errors="replace")), None


def batch(options, first, last):
    """The seeds of one batch that differ, each with what was seen."""
    work = options["work"] / f"b{first}"
    work.mkdir(parents=True, exist_ok=True)
    kind = options["maker"]
    text = kind.module(first, last)
    (work / "m.ir").write_text(kind.for_target(text, options["target"]))
    # Where an address has 32 bits a number that goes through one is another: LLVM's answer is then the same target's.
    alike = options["target"] == "wasm32"
    (work / "m.ll").write_text(llvm_text(kind.for_target(text, "wasm32") if alike else text))
    if options["target"] == "win64":
        rows = "\n".join(f'  {{"{name}", {"&" * data}{name}, {data}}},' for name, data in kind.OUTSIDE)
        externs = "\n".join(f"extern char {name}[];" if data else f"void {name}(void);" for name, data in kind.OUTSIDE)
        (work / "table.c").write_text(f"#include <stdint.h>\n{externs}\ntypedef int64_t (*fn)(void);\nfn table[{last - first}];\nint const count_of = {last - first}, first = {first};\n"
                                      f"char const object_path[] = \"{work / 'port.o'}\";\nstruct outside {{ char const *name; void *at; int data; }};\nstruct outside const outsides[] = {{\n{rows}\n  {{0, 0, 0}} }};\n")
    entries = ", ".join(f"f{s}" for s in range(first, last))
    externs = "\n".join(f"extern int64_t f{s}(int64_t, int64_t, int32_t, int32_t, double, uint8_t *);" for s in range(first, last))
    (work / ("llvm_table.c" if options["target"] == "win64" else "table.c")).write_text(f"#include <stdint.h>\ntypedef int64_t (*fn)(int64_t, int64_t, int32_t, int32_t, double, uint8_t *);\n{externs}\nfn const table[] = {{{entries}}};\nint const count_of = {last - first}, first = {first};\n")
    seen, sides, steps, known = {}, ["port"], [], options["known"].get(first)
    mark = f"{first} {last} {hashlib.sha256(text.encode()).hexdigest()[:16]}"
    if known is None:
        sides.insert(0, "llvm")
        steps.append(["llc", [options["llc"], "-O0", "-combiner-disabled", "-filetype=obj", *(["-mattr=+bulk-memory,+sign-ext,+nontrapping-fptoint"] if alike else []), "-relocation-model=pic", work / "m.ll", "-o", work / "llvm.o"]])
    elif known[0] != mark:
        return [(first, f"seeds {first} to {last - 1}: the generator writes another text than the file was made from")]
    else:
        seen["llvm"] = dict(zip(range(first, last), known[1:]))
    current = work / "m.ir"
    if options["passes"]:
        made = run([options["opt"], "run", "--verify-each", options["passes"], current], environment={"IYI_TIME_PASSES": "1"})
        for name, count in re.findall(r"(?m)^opt-time\t(\S+)\t(\d+)", made.stderr):
            with options["lock"]:
                options["rewritten"][name] += int(count)
        if made.returncode:
            return [(first, f"seeds {first} to {last - 1}: the optimizer: {made.stderr.strip()[:300]}")]
        current = work / "opt.ir"
        current.write_text(made.stdout)
    steps.append(["native_cg", [options["cg"], "obj", current, work / "port.o", *(["simd128"] if options["simd"] else [])]])
    for name, command in steps:
        made = run(command)
        if made.returncode:
            return [(first, f"seeds {first} to {last - 1}: {name}: {(made.stderr + made.stdout).strip()[:300]}")]
    for side in sides:
        wasm = alike
        foreign = side == "port" and options["target"] == "win64"
        table = "llvm_table.c" if side == "llvm" and options["target"] == "win64" else "table.c"
        parts = [work / table, *(options["work"] / f"{name}{'-win64' * foreign}{'-wasm32' * wasm}.o" for name in ("main", "helpers"))]
        made = run([*(options["wasm_cc"] if wasm else ["cc"]), *(["-no-pie", options["work"] / "loader.o"] if foreign else [work / f"{side}.o"]), *parts, *(["-Wl,--export-table,--export=__stack_pointer"] if wasm else []), "-o", work / side])
        if made.returncode:
            return [(first, f"seeds {first} to {last - 1}: link {side}: {made.stderr.strip()[:300]}")]
        lines = {}
        start = ["node", "--no-warnings", Path(__file__).with_name("lib") / "native_flow_wasm.mjs"] if wasm else []
        if wasm:
            endless = [seed for seed, line in seen.get("llvm", {}).items() if line.endswith(OUT_OF_TIME)]
            printed, status = run_wasm([*start, work / side, 0, *endless], 60)
        else:
            endless, made = [], run([*start, work / side])
            printed, status = made.stdout, made.returncode
        for line in printed.splitlines():
            if len(line.split()) > 1:
                lines[int(line.split()[0])] = line
        if status != 0:
            # One function ended the program, or has no end: each of the rest is run alone.
            for seed in range(first, last):
                if seed in lines or seed in endless:
                    continue
                if wasm:
                    printed, status = run_wasm([*start, work / side, seed], 20)
                    lines[seed] = printed.strip() or f"{seed} {OUT_OF_TIME if status is None else f'status {status}'}"
                else:
                    alone = run([*start, work / side, seed])
                    lines[seed] = alone.stdout.strip() or f"{seed} status {alone.returncode}"
        seen[side] = lines
    if known is None:
        with options["lock"]:
            options["written"][first] = [mark] + [seen["llvm"][s] for s in range(first, last)]
    wrong = [(s, f"seed {s}: LLVM {seen['llvm'].get(s)}, the port {seen['port'].get(s)}") for s in range(first, last) if seen["llvm"].get(s) != seen["port"].get(s) and not (seen["llvm"].get(s) or "").endswith(OUT_OF_TIME)]
    if not options["keep"] and not wrong:
        for path in work.iterdir():
            path.unlink()
        work.rmdir()
    return wrong


def main():
    arguments, options = [], {"passes": "release", "jobs": "2", "batch": "200", "keep": False, "simd": False, "write": False, "known": None, "kind": "code", "target": "linux"}
    rest = iter(sys.argv[1:])
    for word in rest:
        if word in ("--keep", "--write", "--simd"):
            options[word[2:]] = True
        elif word.startswith("--"):
            options[word[2:]] = next(rest)
        else:
            arguments.append(word)
    options["work"] = Path(arguments[0]).resolve()
    options["opt"], options["cg"], options["llc"] = arguments[1:4]
    first, last, size = int(arguments[4]), int(arguments[5]), int(options["batch"])
    options["work"].mkdir(parents=True, exist_ok=True)
    options["maker"] = sys.modules[__name__]
    if options["kind"] != "code":
        sys.path.insert(0, str(Path(__file__).with_name("lib")))
        import native_float_flow
        import native_field_flow
        import native_heap_flow
        import native_int_flow
        import native_loop_flow
        import native_rare_flow
        import native_rule_flow
        import native_widen_flow
        options["maker"] = {"field": native_field_flow, "float": native_float_flow, "heap": native_heap_flow, "int": native_int_flow, "rule": native_rule_flow, "loop": native_loop_flow, "rare": native_rare_flow, "widen": native_widen_flow}[options["kind"]]
    options["wasm_cc"] = [str(Path(os.environ.get("WASI_SDK_PATH", "/opt/wasi-sdk")) / "bin/clang"), "--target=wasm32-wasi"]
    for name, source in options["maker"].sources().items():
        (options["work"] / f"{name}.c").write_text(source)
        subprocess.run(["cc", "-O1", "-ffp-contract=off", "-c", options["work"] / f"{name}.c", "-o", options["work"] / f"{name}.o"], check=True)
        if options["target"] == "wasm32":
            subprocess.run([*options["wasm_cc"], "-O1", "-ffp-contract=off", "-c", options["work"] / f"{name}.c", "-o", options["work"] / f"{name}-wasm32.o"], check=True)
        if options["target"] == "win64":
            subprocess.run(["cc", "-O1", "-ffp-contract=off", "-no-pie", "-fno-pie", "-DWIN64ABI", "-c", options["work"] / f"{name}.c", "-o", options["work"] / f"{name}-win64.o"], check=True)
    if options["target"] == "win64":
        subprocess.run(["cc", "-O1", "-ffp-contract=off", "-no-pie", "-fno-pie", "-c", Path(__file__).with_name("native_win64_loader.c"), "-o", options["work"] / "loader.o"], check=True)
    options["lock"], options["rewritten"], options["written"] = threading.Lock(), collections.Counter(), {}
    path, options["known"] = options["known"], {}
    if path and not options["write"]:
        for part in Path(path).read_text().split("\n\n"):
            rows = part.strip().split("\n")
            options["known"][int(rows[0].split()[0])] = rows
    wrong = 0
    with concurrent.futures.ThreadPoolExecutor(int(options["jobs"])) as pool:
        for found in pool.map(lambda start: batch(options, start, min(last, start + size)), range(first, last, size)):
            for _, what in found:
                print(what, flush=True)
            wrong += len(found)
    if path and options["write"]:
        Path(path).write_bytes(("\n\n".join("\n".join(rows) for _, rows in sorted(options["written"].items())) + "\n").encode())
    if options["rewritten"]:
        print("functions rewritten: " + ", ".join(f"{name} {count}" for name, count in options["rewritten"].items()), flush=True)
    print(f"{options['kind']} flow: {options['passes'] or 'no passes'}: {last - first} functions, {wrong} wrong", flush=True)
    return 1 if wrong else 0


if __name__ == "__main__":
    sys.exit(main())
