/* tls_data.ir written in C (bench/native_amd64_codegen_exercise.sh): linked with the stand-in runtime, this prints
 * what the native program must print. Edit the two files together. */
#include <stdint.h>
#include <stdio.h>

int64_t __fixture_run_on_thread(int64_t (*fn)(int64_t), int64_t arg);

static __thread int64_t d64 __attribute__((aligned(64))) = 65;
static __thread int64_t z8;

static int64_t probe(int64_t k) {
  int64_t bad = (int64_t)((uintptr_t)&d64 & 63);
  int64_t v = d64, z = z8;
  d64 += k;
  z8 += k;
  return v * 1000 + z + bad * 1000000007;
}

int main(void) {
  printf("%ld\n", probe(3));
  printf("%ld\n", __fixture_run_on_thread(probe, 5));
  printf("%ld\n", probe(7));
  return 0;
}
