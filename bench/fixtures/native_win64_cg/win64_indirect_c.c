/* The clang-compiled half of the Windows indirect-call fixture (bench/native_win64_codegen_exercise.sh).
 * win64_indirect.ir, compiled by the native backend, calls the functions here through pointers, and c_drive calls
 * the native ones through pointers. win64_indirect_twin.c is win64_indirect.ir in C. No header of the host is read. */
#include <stdint.h>

int printf(const char *, ...);
typedef int64_t (*six_fn)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);
typedef double (*mixfp_fn)(double, int64_t, double, int64_t, double);
static int64_t h(int64_t acc, int64_t v) { return acc * 3 + v; }

int64_t c_six(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) { return h(h(h(h(h(a, b), c), d), e), f); }
double c_mixfp(double a, int64_t b, double c, int64_t d, double e) { return a * 2 + (double)b + c * 3 + (double)d + e * 5; }
void *c_pick(int32_t k) { return k == 0 ? (void *)c_six : (void *)c_mixfp; }
int64_t c_apply6(six_fn fn, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) { return fn(a, b, c, d, e, f) + 1; }
double c_applyfp(mixfp_fn fn, double a, int64_t b, double c, int64_t d, double e) { return fn(a, b, c, d, e) + 0.5; }

/* The native half. */
int64_t n_six(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f);
double n_mixfp(double a, int64_t b, double c, int64_t d, double e);
int64_t n_apply6(six_fn fn, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f);
double n_applyfp(mixfp_fn fn, double a, int64_t b, double c, int64_t d, double e);
void *n_pick(int32_t k);

/* Calls the native functions through pointers, and has them call back through pointers. */
int64_t c_drive(void) {
  six_fn volatile six = (six_fn)n_pick(0);
  mixfp_fn volatile mix = (mixfp_fn)n_pick(1);
  printf("%lld\n", (long long)six(-1, 2, -3, 4, -5, 6));
  printf("%lld\n", (long long)mix(0.5, 100, 1.5, -200, 2.5));
  printf("%lld\n", (long long)n_apply6(c_six, 21, 22, 23, 24, 25, 26));
  printf("%lld\n", (long long)n_applyfp(c_mixfp, 3.5, -4, 5.5, 6, -7.5));
  printf("%lld\n", (long long)n_apply6(n_six, 31, 32, 33, 34, 35, 36));
  return 12;
}
