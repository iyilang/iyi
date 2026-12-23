/* tls_hosted.ir written in C (bench/native_amd64_codegen_exercise.sh): this prints what the native program must
 * print. Edit the two files together. */
#include <stdint.h>
#include <stdio.h>

static __thread int64_t first = 41;
static __thread int64_t second;

int main(void) {
  second = 7;
  printf("%ld\n", first);
  printf("%ld\n", second);
  printf("%ld\n", (int64_t)1);
  first = 99;
  printf("%ld\n", first);
  printf("%ld\n", first);
  printf("%ld\n", first + 1);
  first = 55;
  printf("%ld\n", first);
  return 0;
}
