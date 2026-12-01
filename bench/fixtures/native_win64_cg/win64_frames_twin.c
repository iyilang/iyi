/* win64_frames.ir written in C: the reference of the Windows frame fixture. It prints the lines the native build
 * of win64_frames.ir must print. Keep the two in step. */
#include <stdint.h>

int printf(const char *, ...);

struct T9 { int64_t w[9]; };
struct R8 { int64_t i[4]; double d[4]; };

static struct T9 mk9_big(int64_t a) {
  struct T9 t;
  for (int k = 0; k < 9; k++)
    t.w[k] = a + 5 + 6 + k * k;
  return t;
}
static int64_t sum9(struct T9 t) {
  int64_t acc = t.w[0];
  for (int k = 1; k < 9; k++)
    acc = acc * 3 + t.w[k];
  return acc;
}
static struct R8 spread(int64_t i1, int64_t i2, int64_t i3, int64_t i4, int64_t i5, int64_t i6, double d1, double d2, double d3, double d4, double d5, double d6) {
  struct R8 r = {{i1 + i6, i2 - i5, i3 * i4, i5 + i6}, {d1 + d6, d2 - d5, d3 * d4, d5 + d6}};
  return r;
}
static int64_t keep(int64_t x) {
  int64_t v[9];
  double d[11];
  for (int k = 1; k <= 8; k++)
    v[k] = x + k;
  for (int k = 1; k <= 10; k++)
    d[k] = (double)v[(k - 1) % 8 + 1] * (0.5 + k);
  int64_t acc = sum9(mk9_big(x));
  struct R8 q = spread(v[1], v[2], v[3], v[4], v[5], v[6], d[1], d[2], d[3], d[4], d[5], d[6]);
  for (int k = 0; k < 4; k++)
    acc = acc * 3 + q.i[k];
  for (int k = 0; k < 4; k++)
    acc = acc * 3 + (int64_t)q.d[k];
  for (int k = 1; k <= 8; k++)
    acc += v[k];
  for (int k = 1; k <= 10; k++)
    acc += (int64_t)d[k];
  return acc;
}
int main(void) {
  printf("%lld\n", (long long)sum9(mk9_big(100)));
  printf("%lld\n", (long long)keep(7));
  printf("%lld\n", (long long)keep(-1234567));
  return 0;
}
