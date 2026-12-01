/* wide_init.ir written in C (bench/native_amd64_codegen_exercise.sh): this prints what the native program must
 * print. Edit the two files together. */
#include <stdint.h>
#include <stdio.h>

typedef __int128 i128;
typedef unsigned __int128 u128;

static i128 gp = (i128)(((u128)0x0123456789abcdefULL << 64) | 0xfedcba9876543210ULL);
static i128 gn = (i128)(((u128)0xffffffffffffffffULL << 64) | 0x0000000000000000ULL);
static i128 gm = (i128)(((u128)0xfffffffffffffffeULL << 64) | 0x0000000000000005ULL);
static __thread i128 tp = (i128)(((u128)0x7000000000000001ULL << 64) | 0x8000000000000002ULL);
static __thread i128 tn = (i128)(((u128)0xffffffffffffffffULL << 64) | 0x0000000000000000ULL);
static __thread i128 tm = (i128)(((u128)0xffffffffffffedccULL << 64) | 0xffffffffffffffffULL);
static const i128 kc = (i128)(((u128)0x55aa55aa55aa55aaULL << 64) | 0x0000000000000001ULL);
static struct { int64_t a; i128 b; } st = {7, (i128)(((u128)0xfffffffffffffffdULL << 64) | 0x0000000000000009ULL)};
static i128 ar[2] = {(i128)(((u128)0x0000000000000001ULL << 64) | 0x0000000000000000ULL), (i128)(((u128)0x8000000000000000ULL << 64) | 0x0000000000000000ULL)};

static void show(const i128 *p) { printf("%ld %ld\n", (int64_t)(*p >> 64), (int64_t)(uint64_t)*p); }

int main(void) {
  show(&gp);
  show(&gn);
  show(&gm);
  show(&tp);
  show(&tn);
  show(&tm);
  show(&kc);
  show(&st.b);
  show(&ar[0]);
  show(&ar[1]);
  i128 slot = gn + 1;
  show(&slot);
  return 0;
}
