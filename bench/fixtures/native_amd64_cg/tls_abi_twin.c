/* tls_abi.ir written in C (bench/native_amd64_codegen_exercise.sh): linked with tls_abi_c.c, this prints what the
 * native program must print. Edit the three files together. */
#include <stdint.h>
#include <stdio.h>

extern __thread int64_t c_counter;
int64_t c_tls_drive(void);
int64_t c_peek(void);

__thread int64_t n_counter = 7;
static __thread int32_t n_zero;
static __thread int64_t n_wide[3] __attribute__((aligned(16))) = {100, 200, 300};

int64_t n_bump(int64_t k) {
  int64_t n = n_counter += k;
  int64_t cn = c_counter += 1;
  int32_t zn = n_zero += 1;
  int64_t wn = n_wide[2] += n;
  return n * 1000000 + cn * 1000 + (int64_t)zn + wn;
}

void *n_addr(void) { return &n_counter; }

int main(void) {
  printf("%ld\n", n_bump(1));
  printf("%ld\n", n_bump(2));
  printf("%ld\n", c_tls_drive());
  printf("%ld\n", n_bump(3));
  printf("%ld\n", c_peek());
  return 0;
}
