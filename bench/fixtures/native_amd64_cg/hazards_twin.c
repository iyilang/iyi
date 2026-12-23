/* hazards.ir written in C: the reference of the x86_64 hazard fixture of
 * bench/native_amd64_codegen_exercise.sh. Unsigned arithmetic stands for the IR's wrapping operations. Keep the
 * two in step. */
#include <stdint.h>
#include <stdio.h>

typedef int64_t i64;
typedef uint64_t u64;

static i64 cells[4];
static const struct {
  int32_t a;
  i64 b;
} pair = {77, -5};
static i64 *mid = &cells[2];
static i64 (*fptr)(i64);
static struct {
  int8_t a;
  int16_t b;
  int32_t c;
  i64 d;
  float e;
  double f;
  uint8_t g;
} gs = {-3, -300, -70000, -5000000000ll, -1.5f, -2.25, (uint8_t)-9};

static i64 mix(i64 acc, i64 v) { return (i64)((u64)acc * 31 + (u64)v); }
static i64 sub(i64 a, i64 b) { return (i64)((u64)a - (u64)b); }
static i64 shl(i64 a, i64 n) { return (i64)((u64)a << n); }
static i64 lshr(i64 a, i64 n) { return (i64)((u64)a >> n); }

static i64 sub_shift(i64 a, i64 b, i64 d3, i64 c4) {
  i64 s1 = sub(a, b), s2 = sub(b, a), s3 = sub(d3, c4), s4 = sub(c4, d3);
  i64 sh1 = shl(c4, a & 63);
  i64 sh2 = lshr(d3, c4 & 63);
  i64 sh3 = a >> (d3 & 63);
  i64 sh4 = shl(b, b & 7);
  i64 sh5 = s2 >> (c4 & 63);
  i64 r = mix(s1, s2);
  r = mix(r, s3);
  r = mix(r, s4);
  r = mix(r, sh1);
  r = mix(r, sh2);
  r = mix(r, sh3);
  r = mix(r, sh4);
  return mix(r, sh5);
}

static i64 divs(i64 a, i64 b, i64 d3, i64 c4) {
  i64 q1 = a / d3, m1 = a % d3;
  i64 q2 = (i64)((u64)b / (u64)d3), m2 = (i64)((u64)b % (u64)d3);
  i64 q3 = d3 / c4;
  i64 m3 = (i64)((u64)c4 % (u64)b);
  int32_t a32 = (int32_t)a, c32 = (int32_t)c4;
  i64 q4e = (i64)(a32 / c32);
  i64 m4e = (i64)((uint32_t)a32 % (uint32_t)c32);
  uint8_t a8 = (uint8_t)a, c8 = (uint8_t)c4;
  i64 q5e = (i64)(uint8_t)(a8 / c8);
  i64 m5e = (i64)(int8_t)((int8_t)a8 % (int8_t)c8);
  i64 r = mix(q1, m1);
  r = mix(r, q2);
  r = mix(r, m2);
  r = mix(r, q3);
  r = mix(r, m3);
  r = mix(r, q4e);
  r = mix(r, m4e);
  r = mix(r, q5e);
  return mix(r, m5e);
}

static i64 flags(i64 a, i64 b) {
  int lt = a < b;
  i64 z1 = lt ? 0 : a;
  i64 z2 = lt ? b : 0;
  i64 e1 = a == 0;
  i64 u1 = (u64)a > (u64)b;
  int both = lt && b != 0;
  i64 z3 = both ? 0 : 1000;
  i64 z4 = a <= 0 ? z1 : z2;
  i64 s1 = (u64)b >= (u64)a ? -1 : 0;
  i64 r = mix(z1, z2);
  r = mix(r, e1);
  r = mix(r, u1);
  r = mix(r, z3);
  r = mix(r, z4);
  return mix(r, s1);
}

static i64 widths(i64 a) {
  uint32_t x32 = (uint32_t)a + 2147483647u;
  uint16_t x16 = (uint16_t)((uint16_t)a * 257u);
  uint8_t x8 = (uint8_t)((uint8_t)a * 3u);
  i64 r = mix((i64)x32, (i64)(int32_t)x32);
  r = mix(r, (i64)(x32 >> 3));
  r = mix(r, (i64)x16);
  r = mix(r, (i64)(int16_t)x16);
  r = mix(r, (i64)(uint16_t)(x16 >> 3));
  r = mix(r, (i64)x8);
  r = mix(r, (i64)(int8_t)x8);
  r = mix(r, (i64)(uint8_t)(x8 >> 3));
  r = mix(r, a & 1);
  return mix(r, (a & 1) ? -1 : 0);
}

static i64 consts(i64 a) {
  i64 c2 = (i64)(((u64)a + 1311768467463790320ull) ^ (u64)-1099511627776ll);
  i64 r = mix(c2, 4294967295ll);
  r = mix(r, 2147483648ll);
  r = mix(r, -1);
  r = mix(r, -2147483648ll);
  r = mix(r, 2147483647ll);
  r = mix(r, INT64_MIN);
  r = mix(r, 4294967296ll);
  r = mix(r, -2147483649ll);
  return (r & 72057594037927935ll) | 1152921504606846976ll;
}

static i64 leaf(i64 x) { return x + 1000; }

__attribute__((noinline)) static i64 scrub(i64 x) {
  __asm__ volatile("movq $99, %%rax; movq $99, %%rcx; movq $99, %%rdx; movq $99, %%rsi; movq $99, %%rdi; movq $99, %%r8; "
                   "movq $99, %%r9; movq $99, %%r10; movq $99, %%r11"
                   ::: "rax", "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11");
  return x + 1;
}

__attribute__((noinline)) static i64 live_out(i64 a, i64 b) {
  i64 v = a * 7;
  i64 c = scrub(b);
  if (c > 0)
    return v + c;
  return v - c;
}

static i64 ripdata(i64 a) {
  cells[0] = a;
  cells[1] = a + 11;
  cells[2] = a + 22;
  cells[3] = a + 33;
  fptr = leaf;
  i64 called = fptr(cells[3]);
  i64 r = mix(cells[0], cells[3]);
  r = mix(r, *mid);
  r = mix(r, (i64)pair.a);
  r = mix(r, pair.b);
  return mix(r, called);
}

static int64_t sparse(int64_t v) {
  switch (v) {
    case -900: return 1001;
    case -7: return 1002;
    case 0: return 1003;
    case 3: return 1004;
    case 40: return 1005;
    case 41: return 1006;
    case 500: return 1007;
    case 9000: return 1008;
    case 70000: return 1009;
    case 5000000000ll: return 1010;
    case -5000000000ll: return 1011;
    default: return v + 7;
  }
}

static int64_t bytes(int8_t c) {
  switch (c) {
    case 10: return 1;
    case 32: return 2;
    case 92: return 3;
    case 123: return 4;
    case -5: return 5;
    default: return 6;
  }
}

static int64_t sweep(void) {
  int64_t acc = 0;
  int64_t i = -5000000010ll;
  do {
    acc = acc * 31 + sparse(i);
    i += i < -4999999980ll ? 1 : 1250000003ll;
  } while (i < 5000000020ll);
  return acc;
}

static int64_t sweep_small(void) {
  int64_t acc = 0;
  for (int64_t i = -1000; i < 9100; i++) acc = acc * 31 + sparse(i);
  return acc;
}

static int64_t sweep_bytes(void) {
  int64_t acc = 0;
  for (int64_t i = 0; i < 256; i++) acc = acc * 7 + bytes((int8_t)i);
  return acc;
}

static i64 ripstruct(i64 k) {
  gs.a = (int8_t)((uint8_t)gs.a + (uint8_t)k);
  gs.b = (int16_t)((uint16_t)gs.b + (uint16_t)k);
  gs.c = (int32_t)((uint32_t)gs.c + (uint32_t)k);
  gs.d = (i64)((u64)gs.d + (u64)k);
  gs.e = gs.e + (float)k;
  gs.f = gs.f + (double)k;
  gs.g = (uint8_t)(gs.g - (uint8_t)k);
  i64 r = mix((i64)gs.a, (i64)gs.b);
  r = mix(r, (i64)gs.c);
  r = mix(r, gs.d);
  r = mix(r, (i64)gs.e);
  r = mix(r, (i64)gs.f);
  return mix(r, (i64)gs.g);
}

int main(void) {
  printf("%ld\n", sub_shift(1000, 7, -123456789, 45));
  printf("%ld\n", sub_shift(-5, 9000000000ll, 77, -3));
  printf("%ld\n", divs(1000003, 987654321987ll, 37, 5));
  printf("%ld\n", divs(-1000003, 13, -41, 7));
  printf("%ld\n", flags(3, 9));
  printf("%ld\n", flags(9, 3));
  printf("%ld\n", flags(0, 0));
  printf("%ld\n", flags(-4, 0));
  printf("%ld\n", widths(81985529216486895ll));
  printf("%ld\n", widths(-2));
  printf("%ld\n", consts(5));
  printf("%ld\n", ripdata(4000));
  printf("%ld\n", ripdata(-8));
  printf("%ld\n", sweep());
  printf("%ld\n", sweep_small());
  printf("%ld\n", sweep_bytes());
  printf("%ld\n", live_out(6, 10));
  printf("%ld\n", live_out(6, -5));
  printf("%ld\n", ripstruct(100));
  printf("%ld\n", ripstruct(-77777));
  return 0;
}
