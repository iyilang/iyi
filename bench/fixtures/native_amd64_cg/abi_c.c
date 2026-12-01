/* The cc-compiled half of the System V conformance fixture (bench/native_amd64_codegen_exercise.sh).
 * abi.ir, compiled by the native backend, calls every c_ function here, and c_drive calls every n_ function
 * there. abi_twin.c is abi.ir written in C: linked with this file it prints what the native program must print.
 * Every callee adds 1000000 to its result when the stack was not 16-byte aligned at the call. */
#include <emmintrin.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>

#define MISALIGNED() ((((uintptr_t)__builtin_frame_address(0)) & 15) ? 1000000 : 0)
static int64_t h(int64_t acc, int64_t v) { return acc * 3 + v; }

struct II { int32_t a; int32_t b; };
struct LL { int64_t a; int64_t b; };
struct DD { double a; double b; };
struct LD { int64_t a; double b; };
struct FF { float a; float b; };
struct FI { float a; int32_t b; };
struct BIG { int64_t a; int64_t b; int64_t c; };

/* An aligned 16-byte store into the frame: movaps or movdqa, which traps on a misaligned stack. */
__attribute__((noinline)) int64_t c_aligned(int64_t x) {
  volatile __m128i slot;
  slot = _mm_set_epi64x(x + 1, x);
  __m128i w = slot;
  int64_t out[2];
  _mm_storeu_si128((__m128i *)out, w);
  return out[0] + out[1] + MISALIGNED();
}

int64_t c_mix(int64_t i1, double d1, int64_t i2, double d2, int64_t i3, double d3, int64_t i4, double d4, int64_t i5, double d5, int64_t i6, double d6, int64_t i7, double d7, int64_t i8, double d8, double d9, double d10, int32_t i9, float f11) {
  return h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(h(i1, (int64_t)d1), i2), (int64_t)d2), i3), (int64_t)d3), i4), (int64_t)d4), i5), (int64_t)d5), i6), (int64_t)d6), i7), (int64_t)d7), i8), (int64_t)d8), (int64_t)d9), (int64_t)d10), (int64_t)i9), (int64_t)f11) + MISALIGNED() + c_aligned(1) - 3;
}

int64_t c_ii(struct II s) { return h((int64_t)s.a, (int64_t)s.b) + MISALIGNED(); }
int64_t c_ll(struct LL s) { return h(s.a, s.b) + MISALIGNED(); }
int64_t c_dd(struct DD s) { return h((int64_t)s.a, (int64_t)s.b) + MISALIGNED(); }
int64_t c_ld(struct LD s) { return h(s.a, (int64_t)s.b) + MISALIGNED(); }
int64_t c_ff(struct FF s) { return h((int64_t)s.a, (int64_t)s.b) + MISALIGNED(); }
int64_t c_fi(struct FI s) { return h((int64_t)s.a, (int64_t)s.b) + MISALIGNED(); }
int64_t c_big(struct BIG s) { return h(h(s.a, s.b), s.c) + MISALIGNED(); }
int64_t c_ll_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, struct LL s) {
  return h(h(h(h(h(h(a, b), c), d), e), s.a), s.b) + MISALIGNED();
}
int64_t c_ld_mixedfull(double d1, double d2, double d3, double d4, double d5, double d6, double d7, double d8, struct LD s) {
  return h(h(h(h(h(h(h(h(h((int64_t)d1, (int64_t)d2), (int64_t)d3), (int64_t)d4), (int64_t)d5), (int64_t)d6), (int64_t)d7), (int64_t)d8), s.a), (int64_t)s.b) + MISALIGNED();
}
struct II c_ret_ii(int32_t a, int32_t b) {
  struct II r = {a, b};
  return r;
}
struct LL c_ret_ll(int64_t a, int64_t b) {
  struct LL r = {a, b};
  return r;
}
struct DD c_ret_dd(double a, double b) {
  struct DD r = {a, b};
  return r;
}
struct LD c_ret_ld(int64_t a, double b) {
  struct LD r = {a, b};
  return r;
}
struct FF c_ret_ff(float a, float b) {
  struct FF r = {a, b};
  return r;
}
struct FI c_ret_fi(float a, int32_t b) {
  struct FI r = {a, b};
  return r;
}
struct BIG c_ret_big(int64_t v) {
  struct BIG r = {v, v * 2, v * 3};
  return r;
}
/* Writes into its own copy; the caller prints its object afterwards. */
int64_t c_byval(struct BIG s) {
  int64_t r = h(h(s.a, s.b), s.c) + MISALIGNED();
  s.a = -1;
  return r;
}
/* One letter per variadic argument: i an int64_t, d a double. Reading a double needs al to have said that xmm
 * registers carry arguments. */
int64_t c_va(const char *types, ...) {
  va_list ap;
  int64_t acc = 0;
  va_start(ap, types);
  for (const char *t = types; *t; t++)
    acc = h(acc, *t == 'd' ? (int64_t)va_arg(ap, double) : va_arg(ap, int64_t));
  va_end(ap);
  return acc + MISALIGNED();
}
int64_t c_seven(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f, int64_t g) {
  return h(h(h(h(h(h(a, b), c), d), e), f), g) + MISALIGNED() + c_aligned(1) - 3;
}

/* c_id returns its argument and destroys every caller-saved general register on the way.
 * c_callee_saved_probe(fn, arg) fills rbx, rbp and r12..r15 with sentinels, calls fn(arg), and returns its result,
 * or minus a bit mask of the registers fn did not preserve (bit 0 rbx, 1 rbp, 2..5 r12..r15). */
__asm__(".text\n"
        ".globl c_id\n"
        ".type c_id,@function\n"
        "c_id:\n"
        "  movq %rdi, %rax\n"
        "  movq $0x5a5a5a5a, %rcx\n"
        "  movq %rcx, %rdx\n"
        "  movq %rcx, %rsi\n"
        "  movq %rcx, %rdi\n"
        "  movq %rcx, %r8\n"
        "  movq %rcx, %r9\n"
        "  movq %rcx, %r10\n"
        "  movq %rcx, %r11\n"
        "  ret\n"
        ".globl c_callee_saved_probe\n"
        ".type c_callee_saved_probe,@function\n"
        "c_callee_saved_probe:\n"
        "  pushq %rbx\n"
        "  pushq %rbp\n"
        "  pushq %r12\n"
        "  pushq %r13\n"
        "  pushq %r14\n"
        "  pushq %r15\n"
        "  subq $8, %rsp\n"
        "  movq $0x1111111111111111, %rbx\n"
        "  movq $0x2222222222222222, %rbp\n"
        "  movq $0x3333333333333333, %r12\n"
        "  movq $0x4444444444444444, %r13\n"
        "  movq $0x5555555555555555, %r14\n"
        "  movq $0x6666666666666666, %r15\n"
        "  movq %rdi, %rax\n"
        "  movq %rsi, %rdi\n"
        "  call *%rax\n"
        "  xorl %ecx, %ecx\n"
        "  movq $0x1111111111111111, %rdx\n"
        "  cmpq %rdx, %rbx\n"
        "  je 1f\n"
        "  orq $1, %rcx\n"
        "1:\n"
        "  movq $0x2222222222222222, %rdx\n"
        "  cmpq %rdx, %rbp\n"
        "  je 2f\n"
        "  orq $2, %rcx\n"
        "2:\n"
        "  movq $0x3333333333333333, %rdx\n"
        "  cmpq %rdx, %r12\n"
        "  je 3f\n"
        "  orq $4, %rcx\n"
        "3:\n"
        "  movq $0x4444444444444444, %rdx\n"
        "  cmpq %rdx, %r13\n"
        "  je 4f\n"
        "  orq $8, %rcx\n"
        "4:\n"
        "  movq $0x5555555555555555, %rdx\n"
        "  cmpq %rdx, %r14\n"
        "  je 5f\n"
        "  orq $16, %rcx\n"
        "5:\n"
        "  movq $0x6666666666666666, %rdx\n"
        "  cmpq %rdx, %r15\n"
        "  je 6f\n"
        "  orq $32, %rcx\n"
        "6:\n"
        "  testq %rcx, %rcx\n"
        "  je 7f\n"
        "  movq %rcx, %rax\n"
        "  negq %rax\n"
        "7:\n"
        "  addq $8, %rsp\n"
        "  popq %r15\n"
        "  popq %r14\n"
        "  popq %r13\n"
        "  popq %r12\n"
        "  popq %rbp\n"
        "  popq %rbx\n"
        "  ret\n");
int64_t c_callee_saved_probe(int64_t (*fn)(int64_t), int64_t arg);

/* The native half. */
int64_t n_mix(int64_t i1, double d1, int64_t i2, double d2, int64_t i3, double d3, int64_t i4, double d4, int64_t i5, double d5, int64_t i6, double d6, int64_t i7, double d7, int64_t i8, double d8, double d9, double d10, int32_t i9, float f11);
int64_t n_ii(struct II s);
int64_t n_ll(struct LL s);
int64_t n_dd(struct DD s);
int64_t n_ld(struct LD s);
int64_t n_ff(struct FF s);
int64_t n_fi(struct FI s);
int64_t n_big(struct BIG s);
int64_t n_ll_after5(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, struct LL s);
int64_t n_ld_mixedfull(double d1, double d2, double d3, double d4, double d5, double d6, double d7, double d8, struct LD s);
struct II n_ret_ii(int32_t a, int32_t b);
struct LL n_ret_ll(int64_t a, int64_t b);
struct DD n_ret_dd(double a, double b);
struct LD n_ret_ld(int64_t a, double b);
struct FF n_ret_ff(float a, float b);
struct FI n_ret_fi(float a, int32_t b);
struct BIG n_ret_big(int64_t v);
int64_t n_byval(struct BIG s);
int64_t n_callee_saved(int64_t x);
int64_t n_align(int64_t x);

/* Calls every n_ function and prints one line per result. */
int64_t c_drive(void) {
  printf("%ld\n", n_mix(3LL, 1.5, 5LL, -2.5, 7LL, 3.5, 9LL, -4.5, 11LL, 5.5, 13LL, -6.5, 15LL, 7.5, 17LL, -8.5, 9.5, 10.5, 19, -11.5f));
  struct II a_ii = {-5, 6};
  printf("%ld\n", n_ii(a_ii));
  struct LL a_ll = {-7LL, 8000000000LL};
  printf("%ld\n", n_ll(a_ll));
  struct DD a_dd = {-9.5, 10.25};
  printf("%ld\n", n_dd(a_dd));
  struct LD a_ld = {-11LL, 12.5};
  printf("%ld\n", n_ld(a_ld));
  struct FF a_ff = {13.5f, 14.25f};
  printf("%ld\n", n_ff(a_ff));
  struct FI a_fi = {-15.5f, 16};
  printf("%ld\n", n_fi(a_fi));
  struct BIG a_big = {17LL, 18LL, -19LL};
  printf("%ld\n", n_big(a_big));
  struct LL l5 = {1234567890123LL, -98765LL};
  printf("%ld\n", n_ll_after5(10, 20, 30, 40, 50, l5));
  struct LD m8 = {77LL, 9.75};
  printf("%ld\n", n_ld_mixedfull(2.25, 4.5, 6.75, 9.0, 11.25, 13.5, 15.75, 18.0, m8));
  struct II r_ii = n_ret_ii(11, -22);
  printf("%ld\n", h((int64_t)r_ii.a, (int64_t)r_ii.b));
  struct LL r_ll = n_ret_ll(1234567890123LL, -98765LL);
  printf("%ld\n", h(r_ll.a, r_ll.b));
  struct DD r_dd = n_ret_dd(3.5, -7.25);
  printf("%ld\n", h((int64_t)r_dd.a, (int64_t)r_dd.b));
  struct LD r_ld = n_ret_ld(77LL, 9.75);
  printf("%ld\n", h(r_ld.a, (int64_t)r_ld.b));
  struct FF r_ff = n_ret_ff(1.5f, -2.5f);
  printf("%ld\n", h((int64_t)r_ff.a, (int64_t)r_ff.b));
  struct FI r_fi = n_ret_fi(6.5f, -40);
  printf("%ld\n", h((int64_t)r_fi.a, (int64_t)r_fi.b));
  struct BIG rb = n_ret_big(40);
  printf("%ld\n", h(h(rb.a, rb.b), rb.c));
  struct BIG bv = {7, 8, 9};
  printf("%ld\n", n_byval(bv));
  printf("%ld\n", bv.a);
  printf("%ld\n", c_callee_saved_probe(n_callee_saved, 5));
  printf("%ld\n", n_align(2));
  return MISALIGNED();
}
