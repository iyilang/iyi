/* win64_naked.ir written in C: the reference of the Windows naked-function fixture. It prints the lines the native
 * build of win64_naked.ir must print. Keep the two in step. */
#include <stdint.h>

int printf(const char *, ...);

static int64_t addimm(int64_t a) { return a + 7; }
static int64_t pair(int64_t a, int64_t b) {
  (void)b;
  return a + 1;
}
int main(void) {
  printf("%lld\n", (long long)addimm(30));
  printf("%lld\n", (long long)pair(3, 4));
  return 0;
}
