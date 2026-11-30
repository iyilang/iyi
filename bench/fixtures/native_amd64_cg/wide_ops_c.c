/* The cc-compiled half of the i128 operations fixture (bench/native_amd64_codegen_exercise.sh): main calls every
 * n_ function of wide_ops.ir and prints each result's two halves. wide_ops_twin.c is wide_ops.ir written in C:
 * linked with this file it prints what the native program must print. The division helpers are rt_stub.c's; the
 * two conversion helpers are here, with the runtime's meaning (a NaN is 0, a value outside the type its nearest
 * bound), so the signed and the unsigned one differ on every negative value. */
#include <stdint.h>
#include <stdio.h>

typedef __int128 i128;
typedef unsigned __int128 u128;

i128 n_zext8(int64_t x);
i128 n_zext16(int64_t x);
i128 n_zext32(int64_t x);
i128 n_sext8(int64_t x);
i128 n_sext32(int64_t x);
int64_t n_trunc8(i128 w, int64_t y);
int64_t n_trunc16(i128 w, int64_t y);
int64_t n_trunc32(i128 w, int64_t y);
i128 n_sdiv(i128 a, i128 b);
i128 n_udiv(i128 a, i128 b);
i128 n_srem(i128 a, i128 b);
i128 n_urem(i128 a, i128 b);
i128 n_fptosi(double x);
i128 n_fptoui(double x);
i128 n_fptosi32(float x);
i128 n_fptoui32(float x);
i128 n_smul(i128 a, i128 b);
int64_t n_smul_overflows(i128 a, i128 b);

i128 __iyi_native_fptosi_sat_i128(double x) {
  const double bound = 170141183460469231731687303715884105728.0; /* 2^127 */
  if (x != x)
    return 0;
  if (x >= bound)
    return (i128)(~(u128)0 >> 1);
  if (x <= -bound)
    return (i128)((u128)1 << 127);
  return (i128)x;
}
u128 __iyi_native_fptoui_sat_i128(double x) {
  const double bound = 340282366920938463463374607431768211456.0; /* 2^128 */
  if (!(x > 0))
    return 0;
  if (x >= bound)
    return ~(u128)0;
  return (u128)x;
}

static i128 make(uint64_t hi, uint64_t lo) { return (i128)(((u128)hi << 64) | lo); }
static void show(const char *what, i128 w) {
  printf("%s %016lx%016lx\n", what, (uint64_t)((u128)w >> 64), (uint64_t)w);
}

int main(void) {
  static const int64_t narrow[] = {0, 1, 127, 128, 255, 256, 32767, 32768, 65535, 65536, 2147483647LL, 2147483648LL,
                                   4294967295LL, 4294967296LL, -1, -128, -129, -32768, -2147483648LL, 0x1234567890abcdefLL};
  for (unsigned i = 0; i < sizeof narrow / sizeof narrow[0]; i++) {
    show("zext8", n_zext8(narrow[i]));
    show("zext16", n_zext16(narrow[i]));
    show("zext32", n_zext32(narrow[i]));
    show("sext8", n_sext8(narrow[i]));
    show("sext32", n_sext32(narrow[i]));
  }
  static const uint64_t words[] = {0, 1, 0x7f, 0x80, 0xff, 0x100, 0x180, 0x17f, 0x7fff, 0x8000, 0x18000, 0xffff,
                                   0x7fffffff, 0x80000000ULL, 0x180000000ULL, 0xffffffffULL, 0xfedcba9876543210ULL};
  for (unsigned i = 0; i < sizeof words / sizeof words[0]; i++)
    for (unsigned j = 0; j < 3; j++) {
      i128 w = make(j * 0x0123456789abcdefULL, words[i]);
      int64_t y = (int64_t)words[(i + j) % (sizeof words / sizeof words[0])];
      printf("trunc %ld %ld %ld\n", n_trunc8(w, y), n_trunc16(w, y), n_trunc32(w, y));
      printf("trunc0 %ld %ld %ld\n", n_trunc8(w, 0), n_trunc16(w, 0), n_trunc32(w, 0));
    }
  static const uint64_t parts[][4] = {
      {0, 100, 0, 7},
      {0x8000000000000000ULL, 5, 0, 3},                              /* 2^127 + 5: negative when signed */
      {0xffffffffffffffffULL, 0xffffffffffffffffULL, 0, 10},         /* -1, or 2^128 - 1 */
      {0xfffffffffffffff0ULL, 0x123456789abcdef0ULL, 0, 0x10001},
      {0x7fffffffffffffffULL, 0xffffffffffffffffULL, 0xffffffffffffffffULL, 0xfffffffffffffffdULL}, /* by -3 */
      {0xc000000000000000ULL, 0, 0x8000000000000000ULL, 1},          /* both negative when signed */
      {0x0123456789abcdefULL, 0xfedcba9876543210ULL, 0x0000000000000001ULL, 0x0000000000000001ULL},
  };
  for (unsigned i = 0; i < sizeof parts / sizeof parts[0]; i++) {
    i128 a = make(parts[i][0], parts[i][1]), b = make(parts[i][2], parts[i][3]);
    show("sdiv", n_sdiv(a, b));
    show("udiv", n_udiv(a, b));
    show("srem", n_srem(a, b));
    show("urem", n_urem(a, b));
  }
  static const double doubles[] = {0.0, 0.75, -0.75, 1.0, -1.0, 12345678901234567890.0, -12345678901234567890.0,
                                   1e30, -1e30, 1.7e38, -1.7e38, 3.4e38, 1e39, -1e39, 4294967296.5, -4294967296.5};
  for (unsigned i = 0; i < sizeof doubles / sizeof doubles[0]; i++) {
    show("fptosi", n_fptosi(doubles[i]));
    show("fptoui", n_fptoui(doubles[i]));
    show("fptosi32", n_fptosi32((float)doubles[i]));
    show("fptoui32", n_fptoui32((float)doubles[i]));
  }
  double nan = __builtin_nan("");
  show("fptosi", n_fptosi(nan));
  show("fptoui", n_fptoui(nan));
  static const uint64_t factors[][4] = {
      {0, 3, 0, 5},
      {1, 0, 1, 0},                                                   /* 2^64 * 2^64: only the high cross term */
      {1, 0, 0, 0x8000000000000000ULL},                               /* 2^64 * 2^63 = 2^127: bit 127 */
      {0xffffffffffffffffULL, 0, 0, 0x8000000000000000ULL},           /* -2^64 * 2^63 = -2^127: no overflow */
      {2, 0, 0x4000000000000000ULL, 0},                               /* a cross product past 2^64 */
      {0, 0xffffffffffffffffULL, 0, 0xffffffffffffffffULL},
      {0xffffffffffffffffULL, 0xffffffffffffffffULL, 0x8000000000000000ULL, 0}, /* -1 * -2^127 */
      {0xfffffffffffffffeULL, 0, 0xffffffffffffffffULL, 0},           /* -2^65 * -2^64 */
      {0x0000000100000000ULL, 0, 0, 0x0000000100000000ULL},           /* 2^96 * 2^32 = 2^128 */
      {0x0000000000000003ULL, 5, 0x0000000000000007ULL, 9},
  };
  for (unsigned i = 0; i < sizeof factors / sizeof factors[0]; i++) {
    i128 a = make(factors[i][0], factors[i][1]), b = make(factors[i][2], factors[i][3]);
    show("smul", n_smul(a, b));
    printf("smul overflows %ld\n", n_smul_overflows(a, b));
  }
  return 0;
}
