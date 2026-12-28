#include <stdio.h>

static long ahead(long x, long k) { return x > 0 ? x * k : x + k; }

static long back(long n, long k) {
  long s = 0;
  for (long i = 0; i < n; i++) s += i ^ k;
  return s;
}

int main(void) {
  for (long k = 96; k <= 140; k++) printf("%ld\n", ahead(3, k) + ahead(-7, k) * 1000 + back(5, k) * 1000000);
  return 0;
}
