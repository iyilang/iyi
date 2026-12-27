#include <stdio.h>
static int made;
__attribute__((constructor)) static void make(void) { made = 41; }
int twice_of(int (*f)(int), int x);
static int plus(int x) { return x + made - 40; }
int c_entry(const char *s) { printf("%s %d\n", s, made); fflush(stdout); return twice_of(plus, 5); }
