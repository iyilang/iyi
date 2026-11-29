/* win64_abi.ir written in C: the reference of the Win64 conformance fixture. Linked with win64_abi_c.c it prints
 * the lines the native build of win64_abi.ir must print. Keep the two in step. */
#include <stdarg.h>
#include <stdint.h>

int printf(const char *, ...);
static int64_t h(int64_t acc, int64_t v) { return acc * 3 + v; }

struct S1 { int8_t a; };
struct S2 { int16_t a; };
struct S3 { int8_t a; int8_t b; int8_t c; };
struct S4 { int32_t a; };
struct S8 { int32_t a; int32_t b; };
struct D8 { double a; };
struct FI { float a; int32_t b; };
struct LL { int64_t a; int64_t b; };
struct DD { double a; double b; };
struct BIG { int64_t a; int64_t b; int64_t c; };

int64_t c_mix(int64_t, double, int64_t, double, int64_t, double, int64_t, double, int32_t, float);
int64_t c_fpfirst(double, int64_t, float, int32_t, double, int64_t);
int64_t c_six(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);
int64_t c_seven(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);
int64_t c_s1(struct S1);
int64_t c_s2(struct S2);
int64_t c_s3(struct S3);
int64_t c_s4(struct S4);
int64_t c_s8(struct S8);
int64_t c_d8(struct D8);
int64_t c_fi(struct FI);
int64_t c_ll(struct LL);
int64_t c_dd(struct DD);
int64_t c_big(struct BIG);
int64_t c_after4_s8(int64_t, int64_t, int64_t, int64_t, struct S8);
int64_t c_after4_ll(int64_t, int64_t, int64_t, int64_t, struct LL, int64_t);
int64_t c_pos(double, struct S8, double, struct LL, struct D8, struct BIG, struct S3);
struct S1 c_ret_s1(int8_t);
struct S4 c_ret_s4(int32_t);
struct S8 c_ret_s8(int32_t, int32_t);
struct D8 c_ret_d8(double);
struct FI c_ret_fi(float, int32_t);
struct S3 c_ret_s3(int8_t, int8_t, int8_t);
struct LL c_ret_ll(int64_t, int64_t);
struct DD c_ret_dd(double, double);
struct BIG c_ret_big(int64_t, int64_t, int64_t);
int64_t c_aligned(int64_t x);
int64_t c_byval(struct BIG s);
int64_t c_va(const char *types, ...);
int64_t c_home(int64_t a, int64_t b, int64_t c, int64_t d);
int64_t c_wide(__int128 a, int64_t b, __int128 c);
int64_t c_wide_after4(int64_t a, int64_t b, int64_t c, int64_t d, __int128 w, int64_t e);
__int128 c_ret_wide(int64_t lo, int64_t hi);
int64_t c_id(int64_t x);
double c_fid(double x);
int64_t c_drive(void);

int64_t n_mix(int64_t p0, double p1, int64_t p2, double p3, int64_t p4, double p5, int64_t p6, double p7, int32_t p8, float p9) { return h(h(h(h(h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5), (int64_t)p6), (int64_t)p7), (int64_t)p8), (int64_t)p9); }
int64_t n_fpfirst(double p0, int64_t p1, float p2, int32_t p3, double p4, int64_t p5) { return h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5); }
int64_t n_six(int64_t p0, int64_t p1, int64_t p2, int64_t p3, int64_t p4, int64_t p5) { return h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5); }
int64_t n_seven(int64_t p0, int64_t p1, int64_t p2, int64_t p3, int64_t p4, int64_t p5, int64_t p6) { return h(h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5), (int64_t)p6); }
int64_t n_s1(struct S1 p0) { return (int64_t)p0.a; }
int64_t n_s2(struct S2 p0) { return (int64_t)p0.a; }
int64_t n_s3(struct S3 p0) { return h(h((int64_t)p0.a, (int64_t)p0.b), (int64_t)p0.c); }
int64_t n_s4(struct S4 p0) { return (int64_t)p0.a; }
int64_t n_s8(struct S8 p0) { return h((int64_t)p0.a, (int64_t)p0.b); }
int64_t n_d8(struct D8 p0) { return (int64_t)p0.a; }
int64_t n_fi(struct FI p0) { return h((int64_t)p0.a, (int64_t)p0.b); }
int64_t n_ll(struct LL p0) { return h((int64_t)p0.a, (int64_t)p0.b); }
int64_t n_dd(struct DD p0) { return h((int64_t)p0.a, (int64_t)p0.b); }
int64_t n_big(struct BIG p0) { return h(h((int64_t)p0.a, (int64_t)p0.b), (int64_t)p0.c); }
int64_t n_after4_s8(int64_t p0, int64_t p1, int64_t p2, int64_t p3, struct S8 p4) { return h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4.a), (int64_t)p4.b); }
int64_t n_after4_ll(int64_t p0, int64_t p1, int64_t p2, int64_t p3, struct LL p4, int64_t p5) { return h(h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4.a), (int64_t)p4.b), (int64_t)p5); }
int64_t n_pos(double p0, struct S8 p1, double p2, struct LL p3, struct D8 p4, struct BIG p5, struct S3 p6) { return h(h(h(h(h(h(h(h(h(h(h(h((int64_t)p0, (int64_t)p1.a), (int64_t)p1.b), (int64_t)p2), (int64_t)p3.a), (int64_t)p3.b), (int64_t)p4.a), (int64_t)p5.a), (int64_t)p5.b), (int64_t)p5.c), (int64_t)p6.a), (int64_t)p6.b), (int64_t)p6.c); }
struct S1 n_ret_s1(int8_t p0) { struct S1 r = {p0}; return r; }
struct S4 n_ret_s4(int32_t p0) { struct S4 r = {p0}; return r; }
struct S8 n_ret_s8(int32_t p0, int32_t p1) { struct S8 r = {p0, p1}; return r; }
struct D8 n_ret_d8(double p0) { struct D8 r = {p0}; return r; }
struct FI n_ret_fi(float p0, int32_t p1) { struct FI r = {p0, p1}; return r; }
struct S3 n_ret_s3(int8_t p0, int8_t p1, int8_t p2) { struct S3 r = {p0, p1, p2}; return r; }
struct LL n_ret_ll(int64_t p0, int64_t p1) { struct LL r = {p0, p1}; return r; }
struct DD n_ret_dd(double p0, double p1) { struct DD r = {p0, p1}; return r; }
struct BIG n_ret_big(int64_t p0, int64_t p1, int64_t p2) { struct BIG r = {p0, p1, p2}; return r; }

int64_t n_byval(struct BIG s) {
  int64_t r = h(h(s.a, s.b), s.c);
  s.a = 99;
  return r;
}
int64_t n_callee_saved(int64_t x) {
  int64_t r = c_id(x) + (int64_t)c_fid((double)(x + 1) * 2.5);
  for (int k = 1; k <= 8; k++)
    r += x + k;
  for (int k = 1; k <= 10; k++)
    r += (int64_t)((double)(x + (k - 1) % 8 + 1) * (1.5 + k));
  return r;
}
int64_t n_pressure(int64_t x) {
  int64_t s = 0, q;
  for (int k = 1; k <= 12; k++)
    s += x * (k + 2);
  q = s;
  for (int k = 1; k <= 12; k++)
    q ^= x * (k + 2);
  return q;
}
static int64_t al_one(int64_t x) { return c_aligned(x) + x; }
static int64_t al_two(int64_t x) { return c_aligned(x) + x + x * 5; }
static int64_t al_odd_slot(int64_t x) { return c_seven(x, 2, 3, 4, 5, 6, 7) + (int8_t)x; }
int64_t n_align(int64_t x) { return h(h(al_one(x), al_two(x)), al_odd_slot(x)); }
int64_t n_shadow(int64_t x) { return h(h(h(h(c_home(101, 102, 103, 104), x), x + 1), x + 2), x + 3); }
int64_t n_big_frame(int64_t x) {
  int64_t y = x * 9;
  int64_t r = c_aligned(x);
  int64_t i = c_id(y);
  return h(h(h(r, i), (int8_t)x), 7) + y;
}
static int64_t fold(int64_t acc, __int128 w) { return h(h(acc, (int64_t)w), (int64_t)(w >> 64)); }
int64_t n_wide(__int128 a, int64_t b, __int128 c) { return fold(h(h((int64_t)a, (int64_t)(a >> 64)), b), c); }
int64_t n_wide_after4(int64_t a, int64_t b, int64_t c, int64_t d, __int128 w, int64_t e) {
  return h(fold(h(h(h(a, b), c), d), w), e);
}
__int128 n_ret_wide(int64_t lo, int64_t hi) { return ((__int128)hi << 64) | (uint64_t)lo; }
struct LL n_ret_busy(int64_t v) {
  struct LL r = {v, c_id(v)};
  return r;
}

int main(void) {
  {
    printf("%lld\n", (long long)c_mix(-4974957655LL, -53.0, -4986088560LL, 310.75, -4958359600LL, -160.75, -4958995640LL, -390.5, -55828, -239.25f));
  }
  {
    printf("%lld\n", (long long)c_fpfirst(-351.75, -4976361975LL, 496.0f, 92426, 165.75, -4981280775LL));
  }
  {
    printf("%lld\n", (long long)c_six(-4965672335LL, -4994251840LL, -4964993760LL, -4969193435LL, -4973432485LL, -4995606865LL));
  }
  {
    printf("%lld\n", (long long)c_seven(-4993796410LL, -4979870720LL, -4982839290LL, -4990906570LL, -4993023425LL, -4995554310LL, -4988508835LL));
  }
  {
    struct S1 v0 = {-16};
    printf("%lld\n", (long long)c_s1(v0));
  }
  {
    struct S2 v0 = {550};
    printf("%lld\n", (long long)c_s2(v0));
  }
  {
    struct S3 v0 = {-30, -71, 41};
    printf("%lld\n", (long long)c_s3(v0));
  }
  {
    struct S4 v0 = {99999};
    printf("%lld\n", (long long)c_s4(v0));
  }
  {
    struct S8 v0 = {82296, -7954};
    printf("%lld\n", (long long)c_s8(v0));
  }
  {
    struct D8 v0 = {31.0};
    printf("%lld\n", (long long)c_d8(v0));
  }
  {
    struct FI v0 = {23.75f, -12532};
    printf("%lld\n", (long long)c_fi(v0));
  }
  {
    struct LL v0 = {-4986581580LL, -4990700105LL};
    printf("%lld\n", (long long)c_ll(v0));
  }
  {
    struct DD v0 = {-489.75, -236.25};
    printf("%lld\n", (long long)c_dd(v0));
  }
  {
    struct BIG v0 = {-4984265185LL, -4965274085LL, -4967828450LL};
    printf("%lld\n", (long long)c_big(v0));
  }
  {
    struct S8 v0 = {70808, -33203};
    printf("%lld\n", (long long)c_after4_s8(-4998579270LL, -4965481635LL, -4958228650LL, -4983747275LL, v0));
  }
  {
    struct LL v0 = {-4972406075LL, -4986652030LL};
    printf("%lld\n", (long long)c_after4_ll(-4971853710LL, -4984763695LL, -4993308070LL, -4996454370LL, v0, -4994762860LL));
  }
  {
    struct S8 v0 = {43685, -73053};
    struct LL v1 = {-4986905750LL, -4976161455LL};
    struct D8 v2 = {-269.75};
    struct BIG v3 = {-4971242445LL, -4982618770LL, -4981041030LL};
    struct S3 v4 = {-95, 32, 68};
    printf("%lld\n", (long long)c_pos(14.25, v0, 286.0, v1, v2, v3, v4));
  }
  {
    struct S1 r = c_ret_s1(38);
    printf("%lld\n", (long long)(int64_t)r.a);
  }
  {
    struct S4 r = c_ret_s4(-70825);
    printf("%lld\n", (long long)(int64_t)r.a);
  }
  {
    struct S8 r = c_ret_s8(37765, -50415);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct D8 r = c_ret_d8(-477.5);
    printf("%lld\n", (long long)(int64_t)r.a);
  }
  {
    struct FI r = c_ret_fi(247.75f, 24905);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct S3 r = c_ret_s3(-86, 28, -7);
    printf("%lld\n", (long long)h(h((int64_t)r.a, (int64_t)r.b), (int64_t)r.c));
  }
  {
    struct LL r = c_ret_ll(-4970879990LL, -4975786430LL);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct DD r = c_ret_dd(284.0, -126.5);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct BIG r = c_ret_big(-4990295745LL, -4999065970LL, -4986059095LL);
    printf("%lld\n", (long long)h(h((int64_t)r.a, (int64_t)r.b), (int64_t)r.c));
  }
  {
    struct BIG big = {7, 8, 9};
    printf("%lld\n", (long long)c_byval(big));
    printf("%lld\n", (long long)big.a);
    printf("%lld\n", (long long)c_va("ididdi", 5LL, 2.5, -7LL, -4.25, 8.5, 9LL));
    printf("%lld\n", (long long)c_va("dddddiiid", 1.5, 3.0, 4.5, 6.0, 7.5, 11LL, -12LL, 13LL, -9.25));
    __int128 w1 = ((__int128)-72623859790382856LL << 64) | (uint64_t)1234605616436508552LL;
    __int128 w2 = ((__int128)841551897964074616LL << 64) | (uint64_t)-8603657889541918976LL;
    printf("%lld\n", (long long)c_wide(w1, -31, w2));
    printf("%lld\n", (long long)c_wide_after4(1, -2, 3, -4, w2, 77));
    printf("%lld\n", (long long)fold(1, c_ret_wide(1234605616436508552LL, -72623859790382856LL)));
    printf("%lld\n", (long long)n_align(41));
    printf("%lld\n", (long long)n_shadow(9));
    printf("%lld\n", (long long)n_big_frame(6));
    printf("%lld\n", (long long)n_callee_saved(4));
    printf("%lld\n", (long long)n_pressure(3));
    printf("%lld\n", (long long)c_drive());
  }
  return 0;
}
