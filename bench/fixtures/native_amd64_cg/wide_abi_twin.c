/* wide_abi.ir written in C (bench/native_amd64_codegen_exercise.sh): linked with wide_abi_c.c, this prints what
 * the native program must print. Edit the three files together. */
#include <stdint.h>
#include <stdio.h>

typedef __int128 i128;
typedef unsigned __int128 u128;

int64_t c_w_regs(i128 a, i128 b);
int64_t c_w_mid(i128 a, int64_t x, i128 b);
int64_t c_w_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, i128 w, int64_t f);
int64_t c_w_stack(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f, int64_t g, i128 w, int64_t h);
i128 c_w_ret(int64_t hi, int64_t lo);
int64_t c_w_drive(void);

static int64_t fold(i128 w) { return (int64_t)((uint64_t)w * 3u) ^ (int64_t)(w >> 64); }
static i128 make(int64_t hi, uint64_t lo) { return (i128)(((u128)(uint64_t)hi << 64) | lo); }

int64_t n_w_regs(i128 a, i128 b) { return fold(a) * 31 + fold(b); }
int64_t n_w_mid(i128 a, int64_t x, i128 b) { return fold(a) + x * 13 + fold(b) * 17; }
int64_t n_w_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, i128 w, int64_t f) {
  return ((a + b * 2 + c * 3 + d * 4 + e * 5) ^ fold(w)) + f * 7;
}
int64_t n_w_stack(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f, int64_t g, i128 w, int64_t h) {
  return (((a + b + c + d + e + f) * 5 + g) ^ fold(w)) ^ (h * 11);
}
i128 n_w_ret(int64_t hi, int64_t lo) { return make(hi, (uint64_t)lo) + 1; }
int64_t n_w_cmp(i128 a, i128 b) {
  u128 x = (u128)a, y = (u128)b;
  return (int64_t)(a == b) | (int64_t)(a != b) << 1 | (int64_t)(x > y) << 2 | (int64_t)(x >= y) << 3 | (int64_t)(x < y) << 4
       | (int64_t)(x <= y) << 5 | (int64_t)(a > b) << 6 | (int64_t)(a >= b) << 7 | (int64_t)(a < b) << 8 | (int64_t)(a <= b) << 9;
}

int main(void) {
  printf("%ld\n", c_w_regs(make(-5, 0x8000000000000001ull), make(0x0fedcba987654321ll, 0xffffffffffffffffull)));
  printf("%ld\n", c_w_mid(make(1, 2), -3, make(-4, 5)));
  printf("%ld\n", c_w_after5(10, -20, 30, -40, 50, make(0x7fffffffffffffffll, 0x8000000000000000ull), 60));
  printf("%ld\n", c_w_stack(1, 2, 3, 4, 5, 6, -7, make(-8, 9), 10));
  printf("%ld\n", fold(c_w_ret(0x0102030405060708ll, 2)));
  printf("%ld\n", fold(c_w_ret(-1, 1)));
  printf("%ld\n", c_w_drive());
  return 0;
}
