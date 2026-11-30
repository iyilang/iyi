/* tls_align.ir written in C (bench/native_amd64_codegen_exercise.sh): linked with the stand-in runtime, this
 * prints what the native program must print. Edit the two files together. */
#include <stdint.h>
#include <stdio.h>

int64_t __fixture_run_on_thread(int64_t (*fn)(int64_t), int64_t arg);

static __thread int64_t d16 __attribute__((aligned(16))) = 17;
static __thread int64_t d32 __attribute__((aligned(32))) = 33;
static __thread int64_t d64 __attribute__((aligned(64))) = 65;
static __thread int8_t tail_byte = 9;
static __thread int64_t z16 __attribute__((aligned(16)));
static __thread int64_t z32 __attribute__((aligned(32)));
static __thread int64_t z64 __attribute__((aligned(64)));

static int64_t probe(int64_t k) {
  int64_t bad = 0, val = k;
  bad |= (int64_t)((uintptr_t)&d16 & 15);
  val = val * 31 + d16;
  d16 += k;
  bad |= (int64_t)((uintptr_t)&d32 & 31);
  val = val * 31 + d32;
  d32 += k;
  bad |= (int64_t)((uintptr_t)&d64 & 63);
  val = val * 31 + d64;
  d64 += k;
  bad |= (int64_t)((uintptr_t)&z16 & 15);
  val = val * 31 + z16;
  z16 += k;
  bad |= (int64_t)((uintptr_t)&z32 & 31);
  val = val * 31 + z32;
  z32 += k;
  bad |= (int64_t)((uintptr_t)&z64 & 63);
  val = val * 31 + z64;
  z64 += k;
  return val + tail_byte + bad * 1000000007;
}

int main(void) {
  printf("%ld\n", probe(3));
  printf("%ld\n", __fixture_run_on_thread(probe, 5));
  printf("%ld\n", __fixture_run_on_thread(probe, 7));
  printf("%ld\n", probe(11));
  return 0;
}
