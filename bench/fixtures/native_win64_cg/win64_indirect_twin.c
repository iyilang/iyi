/* win64_indirect.ir written in C: the reference of the Windows indirect-call fixture. Linked with
 * win64_indirect_c.c it prints the lines the native build of win64_indirect.ir must print. Keep the two in step. */
#include <stdint.h>

int printf(const char *, ...);
typedef int64_t (*six_fn)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);
typedef double (*mixfp_fn)(double, int64_t, double, int64_t, double);
static int64_t h(int64_t acc, int64_t v) { return acc * 3 + v; }

void *GetCommandLineW(void);
void *c_pick(int32_t k);
int64_t c_apply6(six_fn fn, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f);
double c_applyfp(mixfp_fn fn, double a, int64_t b, double c, int64_t d, double e);
int64_t c_drive(void);

int64_t n_six(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) { return h(h(h(h(h(a, b), c), d), e), f); }
double n_mixfp(double a, int64_t b, double c, int64_t d, double e) { return a * 2 + (double)b + c * 3 + (double)d + e * 5; }
int64_t n_apply6(six_fn fn, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) { return fn(a, b, c, d, e, f) + 1; }
double n_applyfp(mixfp_fn fn, double a, int64_t b, double c, int64_t d, double e) { return fn(a, b, c, d, e) + 0.5; }
double d_mixfp(double a, int64_t b, double c, int64_t d, double e) { return a * 7 - (double)b + c - (double)d * 2 + e; }
static void *table[2] = {(void *)n_six, (void *)n_mixfp};
void *n_pick(int32_t k) { return table[k]; }
static void *(*volatile slot)(void) = GetCommandLineW;

int main(void) {
  six_fn volatile f6 = (six_fn)c_pick(0);
  printf("%lld\n", (long long)f6(11, -22, 33, -44, 55, -66));
  mixfp_fn volatile ff = (mixfp_fn)c_pick(1);
  printf("%lld\n", (long long)ff(1.5, 7, 2.5, -3, 4.5));
  printf("%lld\n", (long long)(slot() != 0));
  six_fn volatile n6 = (six_fn)n_pick(0);
  printf("%lld\n", (long long)n6(1, 2, 3, 4, 5, 6));
  printf("%lld\n", (long long)c_apply6(n_six, 9, 8, 7, 6, 5, 4));
  printf("%lld\n", (long long)c_applyfp(n_mixfp, -6.5, 21, 8.25, -9, 10.0));
  printf("%lld\n", (long long)c_drive());
  printf("%lld\n", (long long)f6(-12, 23, -34, 45, -56, 67));
  printf("%lld\n", (long long)ff(2.5, -8, 1.25, 6, -3.0));
  printf("%lld\n", (long long)c_applyfp(d_mixfp, 1.5, 4, 2.0, 3, 0.25));
  return 0;
}
