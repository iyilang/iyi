/* The cc-compiled half of the i128 System V fixture (bench/native_amd64_codegen_exercise.sh). wide_abi.ir,
 * compiled by the native backend, calls every c_ function here, and c_w_drive calls every n_ function there.
 * wide_abi_twin.c is wide_abi.ir written in C: linked with this file it prints what the native program must
 * print. An __int128 is two INTEGER eightbytes (psABI 3.2.3): two registers, or 16 bytes of stack at a 16-byte
 * boundary, never one half in each. */
#include <stdint.h>

typedef __int128 i128;
typedef unsigned __int128 u128;

int64_t n_w_regs(i128 a, i128 b);
int64_t n_w_mid(i128 a, int64_t x, i128 b);
int64_t n_w_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, i128 w, int64_t f);
int64_t n_w_stack(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f, int64_t g, i128 w, int64_t h);
i128 n_w_ret(int64_t hi, int64_t lo);
int64_t n_w_cmp(i128 a, i128 b);

static int64_t fold(i128 w) { return (int64_t)((uint64_t)w * 5u) ^ (int64_t)(w >> 64); }
static i128 make(int64_t hi, uint64_t lo) { return (i128)(((u128)(uint64_t)hi << 64) | lo); }

/* Both in registers: rdi:rsi and rdx:rcx. */
int64_t c_w_regs(i128 a, i128 b) { return fold(a) * 37 + fold(b); }
/* rdi:rsi, rdx, rcx:r8. */
int64_t c_w_mid(i128 a, int64_t x, i128 b) { return fold(a) + x * 19 + fold(b) * 23; }
/* Five registers are taken: the i128 does not fit the one left and goes to the stack whole; f takes r9. */
int64_t c_w_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, i128 w, int64_t f) {
  return ((a + b * 3 + c * 5 + d * 7 + e * 9) ^ fold(w)) + f * 11;
}
/* g is the first stack word, so the i128 skips a word to its 16-byte boundary; h follows it. */
int64_t c_w_stack(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f, int64_t g, i128 w, int64_t h) {
  return (((a + b + c + d + e + f) * 7 + g) ^ fold(w)) ^ (h * 13);
}
/* Returned in rax (low) and rdx (high). */
i128 c_w_ret(int64_t hi, int64_t lo) { return make(hi, (uint64_t)lo) - 3; }

int64_t c_w_drive(void) {
  int64_t acc = 0;
  acc = acc * 3 + n_w_regs(make(-2, 0xfedcba9876543210ull), make(0x0123456789abcdefll, 7));
  acc = acc * 3 + n_w_mid(make(11, 22), -33, make(-44, 55));
  acc = acc * 3 + n_w_after5(1, -2, 3, -4, 5, make(0x7000000000000001ll, 0x8000000000000002ull), 6);
  acc = acc * 3 + n_w_stack(1, 2, 3, 4, 5, 6, -7, make(-9, 0xffffffffffffffffull), 8);
  acc = acc * 3 + fold(n_w_ret(0x1122334455667788ll, -1));
  acc = acc * 3 + fold(n_w_ret(-1, 0));
  /* Equal high halves, so each ordering is decided by the borrow out of the low halves. */
  acc = acc * 3 + n_w_cmp(make(5, 1), make(5, 2));
  acc = acc * 3 + n_w_cmp(make(-1, 2), make(-1, 1));
  acc = acc * 3 + n_w_cmp(make(1, 0), make(0, 0xffffffffffffffffull));
  acc = acc * 3 + n_w_cmp(make(-3, 7), make(4, 7));
  acc = acc * 3 + n_w_cmp(make(-6, 9), make(-6, 9));
  return acc;
}
