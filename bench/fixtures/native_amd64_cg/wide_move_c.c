/* Calls every function of wide_move.ir (or of its C twin) on buffers of known bytes and prints a hash of all of the target. */
#include <stdio.h>
#define ALL(X) \
  X(copy_16) \
  X(copy_17) \
  X(copy_48) \
  X(copy_64) \
  X(copy_65) \
  X(copy_71) \
  X(copy_72) \
  X(copy_79) \
  X(copy_80) \
  X(copy_96) \
  X(copy_127) \
  X(copy_128) \
  X(copy_200) \
  X(copy_255) \
  X(copy_256) \
  X(zero_16) \
  X(zero_31) \
  X(zero_32) \
  X(zero_33) \
  X(zero_40) \
  X(zero_47) \
  X(zero_48) \
  X(zero_100) \
  X(zero_127) \
  X(zero_128) \
  X(move_up) \
  X(move_down)
#define DECLARE(f) void f(char *, const char *);
ALL(DECLARE)
static char source[320], target[320];
static void check(const char *name, void (*f)(char *, const char *)) {
  unsigned long h = 1469598103934665603ul;
  for (int from = 0; from < 9; from += 3)
    for (int to = 0; to < 16; to += 5) {
      for (int i = 0; i < 320; i++) {
        source[i] = (char)(i * 37 + 11);
        target[i] = (char)(i * 91 + 5);
      }
      f(target + 24 + to, source + 24 + from);
      for (int i = 0; i < 320; i++) h = (h ^ (unsigned char)target[i]) * 1099511628211ul;
    }
  printf("%s %lx\n", name, h);
}
#define CALL(f) check(#f, f);
int main(void) {
  ALL(CALL)
  return 0;
}
