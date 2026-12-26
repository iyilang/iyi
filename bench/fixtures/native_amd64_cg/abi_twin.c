/* abi.ir written in C: the reference of the System V conformance fixture. Linked with abi_c.c it prints the
 * lines the native build of abi.ir must print. Keep the two in step. */
#include <stdint.h>
#include <stdio.h>

static int64_t h(int64_t acc, int64_t v) { return acc * 3 + v; }

struct II { int32_t a; int32_t b; };
struct LL { int64_t a; int64_t b; };
struct DD { double a; double b; };
struct LD { int64_t a; double b; };
struct FF { float a; float b; };
struct FI { float a; int32_t b; };
struct BIG { int64_t a; int64_t b; int64_t c; };

int64_t c_mix(int64_t i1, double d1, int64_t i2, double d2, int64_t i3, double d3, int64_t i4, double d4, int64_t i5, double d5, int64_t i6, double d6, int64_t i7, double d7, int64_t i8, double d8, double d9, double d10, int32_t i9, float f11);
int64_t c_ii(struct II s);
int64_t c_ll(struct LL s);
int64_t c_dd(struct DD s);
int64_t c_ld(struct LD s);
int64_t c_ff(struct FF s);
int64_t c_fi(struct FI s);
int64_t c_big(struct BIG s);
int64_t c_ll_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, struct LL s);
int64_t c_ld_mixedfull(double d1, double d2, double d3, double d4, double d5, double d6, double d7, double d8, struct LD s);
struct II c_ret_ii(int32_t a, int32_t b);
struct LL c_ret_ll(int64_t a, int64_t b);
struct DD c_ret_dd(double a, double b);
struct LD c_ret_ld(int64_t a, double b);
struct FF c_ret_ff(float a, float b);
struct FI c_ret_fi(float a, int32_t b);
struct BIG c_ret_big(int64_t v);
int64_t c_byval(struct BIG s);
int64_t c_va(const char *types, ...);
int64_t c_id(int64_t x);
int64_t c_seven(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f, int64_t g);
int64_t c_drive(void);

int64_t n_mix(int64_t i1, double d1, int64_t i2, double d2, int64_t i3, double d3, int64_t i4, double d4, int64_t i5, double d5, int64_t i6, double d6, int64_t i7, double d7, int64_t i8, double d8, double d9, double d10, int32_t i9, float f11) {
  return h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(i1, (int64_t)d1), i2), (int64_t)d2), i3), (int64_t)d3), i4), (int64_t)d4), i5), (int64_t)d5), i6), (int64_t)d6), i7), (int64_t)d7), i8), (int64_t)d8), (int64_t)d9), (int64_t)d10), (int64_t)i9), (int64_t)f11);
}
int64_t n_ii(struct II s) { return h((int64_t)s.a, (int64_t)s.b); }
int64_t n_ll(struct LL s) { return h(s.a, s.b); }
int64_t n_dd(struct DD s) { return h((int64_t)s.a, (int64_t)s.b); }
int64_t n_ld(struct LD s) { return h(s.a, (int64_t)s.b); }
int64_t n_ff(struct FF s) { return h((int64_t)s.a, (int64_t)s.b); }
int64_t n_fi(struct FI s) { return h((int64_t)s.a, (int64_t)s.b); }
int64_t n_big(struct BIG s) { return h(h(s.a, s.b), s.c); }
int64_t n_ll_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, struct LL s) {
  return h(h(h(h(h(h(a, b), c), d), e), s.a), s.b);
}
int64_t n_ld_mixedfull(double d1, double d2, double d3, double d4, double d5, double d6, double d7, double d8, struct LD s) {
  return h(h(h(h(h(h(h(h(h((int64_t)d1, (int64_t)d2), (int64_t)d3), (int64_t)d4), (int64_t)d5), (int64_t)d6), (int64_t)d7), (int64_t)d8), s.a), (int64_t)s.b);
}
struct II n_ret_ii(int32_t a, int32_t b) {
  struct II r = {a, b};
  return r;
}
struct LL n_ret_ll(int64_t a, int64_t b) {
  struct LL r = {a, b};
  return r;
}
struct DD n_ret_dd(double a, double b) {
  struct DD r = {a, b};
  return r;
}
struct LD n_ret_ld(int64_t a, double b) {
  struct LD r = {a, b};
  return r;
}
struct FF n_ret_ff(float a, float b) {
  struct FF r = {a, b};
  return r;
}
struct FI n_ret_fi(float a, int32_t b) {
  struct FI r = {a, b};
  return r;
}
struct BIG n_ret_big(int64_t v) {
  struct BIG r = {v, v + 1, v + 2};
  return r;
}
int64_t n_byval(struct BIG s) {
  int64_t r = h(h(s.a, s.b), s.c);
  s.a = 99;
  return r;
}
int64_t n_callee_saved(int64_t x) {
  int64_t r = c_id(x);
  for (int k = 1; k <= 8; k++)
    r += x + k;
  return r;
}
int64_t n_align(int64_t x) {
  volatile int8_t slot = (int8_t)x;
  int64_t r = c_seven(x, 2, 3, 4, 5, 6, 7);
  return r + slot;
}
int64_t n_align_args(int64_t x, int64_t a2, int64_t a3, int64_t a4, int64_t a5, int64_t a6, int64_t a7, int64_t a8) {
  return n_align(x) + (a7 - a8);
}

int main(void) {
  printf("%ld\n", c_mix(11LL, 2.5, -13LL, 4.25, 15LL, 6.5, -17LL, 8.75, 19LL, 10.5, -21LL, 12.25, 23LL, 14.5, -25LL, 16.75, 18.5, 20.25, -27, 22.5f));
  struct II a_ii = {11, -22};
  printf("%ld\n", c_ii(a_ii));
  struct LL a_ll = {1234567890123LL, -98765LL};
  printf("%ld\n", c_ll(a_ll));
  struct DD a_dd = {3.5, -7.25};
  printf("%ld\n", c_dd(a_dd));
  struct LD a_ld = {77LL, 9.75};
  printf("%ld\n", c_ld(a_ld));
  struct FF a_ff = {1.5f, -2.5f};
  printf("%ld\n", c_ff(a_ff));
  struct FI a_fi = {6.5f, -40};
  printf("%ld\n", c_fi(a_fi));
  struct BIG a_big = {101LL, -202LL, 303LL};
  printf("%ld\n", c_big(a_big));
  struct LL l5 = {-7LL, 8000000000LL};
  printf("%ld\n", c_ll_after5(1, 2, 3, 4, 5, l5));
  struct LD m8 = {-11LL, 12.5};
  printf("%ld\n", c_ld_mixedfull(1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5, m8));
  struct II r_ii = c_ret_ii(-5, 6);
  printf("%ld\n", h((int64_t)r_ii.a, (int64_t)r_ii.b));
  struct LL r_ll = c_ret_ll(-7LL, 8000000000LL);
  printf("%ld\n", h(r_ll.a, r_ll.b));
  struct DD r_dd = c_ret_dd(-9.5, 10.25);
  printf("%ld\n", h((int64_t)r_dd.a, (int64_t)r_dd.b));
  struct LD r_ld = c_ret_ld(-11LL, 12.5);
  printf("%ld\n", h(r_ld.a, (int64_t)r_ld.b));
  struct FF r_ff = c_ret_ff(13.5f, 14.25f);
  printf("%ld\n", h((int64_t)r_ff.a, (int64_t)r_ff.b));
  struct FI r_fi = c_ret_fi(-15.5f, 16);
  printf("%ld\n", h((int64_t)r_fi.a, (int64_t)r_fi.b));
  struct BIG big = c_ret_big(500);
  printf("%ld\n", h(h(big.a, big.b), big.c));
  printf("%ld\n", c_byval(big));
  printf("%ld\n", big.a);
  printf("%ld\n", c_va("ididdi", 5LL, 2.5, -7LL, -4.25, 8.5, 9LL));
  printf("%ld\n", c_va("dddddddddiiiiiiid", 1.5, 3.0, 4.5, 6.0, 7.5, 9.0, 10.5, 12.0, 13.5, 11LL, 22LL, 33LL, 44LL, 55LL, 66LL, 77LL, -33.5));
  printf("%ld\n", n_align(41));
  printf("%ld\n", n_align_args(41, 2, 3, 4, 5, 6, 7000, -8));
  printf("%ld\n", c_drive());
  return 0;
}
