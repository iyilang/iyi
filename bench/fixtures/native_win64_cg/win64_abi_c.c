/* The clang-compiled half of the Win64 conformance fixture (bench/native_win64_codegen_exercise.sh).
 * win64_abi.ir, compiled by the native backend, calls every c_ function here, and c_drive calls every n_ function
 * there. win64_abi_twin.c is win64_abi.ir written in C: linked with this file it prints what the native program
 * must print. Every callee adds 1000000 to its result when the stack was not 16-byte aligned at the call.
 * No header of the host is read: the file compiles wherever clang targets x86_64-pc-windows-msvc. */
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

/* A local the compiler places at a 16-byte boundary, which it is only when the stack was aligned at the call. */
#define MISALIGNED() __extension__({ volatile _Alignas(16) char probe_[16]; probe_[0] = 0; (((uintptr_t)probe_) & 15) ? 1000000 : 0; })

/* An aligned 16-byte store into the frame: movaps or movdqa, which traps on a misaligned stack. */
typedef long long v2 __attribute__((vector_size(16)));
__attribute__((noinline)) int64_t c_aligned(int64_t x) {
  volatile v2 slot;
  v2 w = {x, x + 1};
  slot = w;
  v2 r = slot;
  return r[0] + r[1] + MISALIGNED();
}

int64_t c_mix(int64_t p0, double p1, int64_t p2, double p3, int64_t p4, double p5, int64_t p6, double p7, int32_t p8, float p9) { return h(h(h(h(h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5), (int64_t)p6), (int64_t)p7), (int64_t)p8), (int64_t)p9) + MISALIGNED() + c_aligned(1) - 3; }
int64_t c_fpfirst(double p0, int64_t p1, float p2, int32_t p3, double p4, int64_t p5) { return h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5) + MISALIGNED(); }
int64_t c_six(int64_t p0, int64_t p1, int64_t p2, int64_t p3, int64_t p4, int64_t p5) { return h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5) + MISALIGNED(); }
int64_t c_seven(int64_t p0, int64_t p1, int64_t p2, int64_t p3, int64_t p4, int64_t p5, int64_t p6) { return h(h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4), (int64_t)p5), (int64_t)p6) + MISALIGNED() + c_aligned(1) - 3; }
int64_t c_s1(struct S1 p0) { return (int64_t)p0.a + MISALIGNED(); }
int64_t c_s2(struct S2 p0) { return (int64_t)p0.a + MISALIGNED(); }
int64_t c_s3(struct S3 p0) { return h(h((int64_t)p0.a, (int64_t)p0.b), (int64_t)p0.c) + MISALIGNED(); }
int64_t c_s4(struct S4 p0) { return (int64_t)p0.a + MISALIGNED(); }
int64_t c_s8(struct S8 p0) { return h((int64_t)p0.a, (int64_t)p0.b) + MISALIGNED(); }
int64_t c_d8(struct D8 p0) { return (int64_t)p0.a + MISALIGNED(); }
int64_t c_fi(struct FI p0) { return h((int64_t)p0.a, (int64_t)p0.b) + MISALIGNED(); }
int64_t c_ll(struct LL p0) { return h((int64_t)p0.a, (int64_t)p0.b) + MISALIGNED(); }
int64_t c_dd(struct DD p0) { return h((int64_t)p0.a, (int64_t)p0.b) + MISALIGNED(); }
int64_t c_big(struct BIG p0) { return h(h((int64_t)p0.a, (int64_t)p0.b), (int64_t)p0.c) + MISALIGNED(); }
int64_t c_after4_s8(int64_t p0, int64_t p1, int64_t p2, int64_t p3, struct S8 p4) { return h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4.a), (int64_t)p4.b) + MISALIGNED(); }
int64_t c_after4_ll(int64_t p0, int64_t p1, int64_t p2, int64_t p3, struct LL p4, int64_t p5) { return h(h(h(h(h(h((int64_t)p0, (int64_t)p1), (int64_t)p2), (int64_t)p3), (int64_t)p4.a), (int64_t)p4.b), (int64_t)p5) + MISALIGNED(); }
int64_t c_pos(double p0, struct S8 p1, double p2, struct LL p3, struct D8 p4, struct BIG p5, struct S3 p6) { return h(h(h(h(h(h(h(h(h(h(h(h((int64_t)p0, (int64_t)p1.a), (int64_t)p1.b), (int64_t)p2), (int64_t)p3.a), (int64_t)p3.b), (int64_t)p4.a), (int64_t)p5.a), (int64_t)p5.b), (int64_t)p5.c), (int64_t)p6.a), (int64_t)p6.b), (int64_t)p6.c) + MISALIGNED(); }
struct S1 c_ret_s1(int8_t p0) { struct S1 r = {p0}; return r; }
struct S4 c_ret_s4(int32_t p0) { struct S4 r = {p0}; return r; }
struct S8 c_ret_s8(int32_t p0, int32_t p1) { struct S8 r = {p0, p1}; return r; }
struct D8 c_ret_d8(double p0) { struct D8 r = {p0}; return r; }
struct FI c_ret_fi(float p0, int32_t p1) { struct FI r = {p0, p1}; return r; }
struct S3 c_ret_s3(int8_t p0, int8_t p1, int8_t p2) { struct S3 r = {p0, p1, p2}; return r; }
struct LL c_ret_ll(int64_t p0, int64_t p1) { struct LL r = {p0, p1}; return r; }
struct DD c_ret_dd(double p0, double p1) { struct DD r = {p0, p1}; return r; }
struct BIG c_ret_big(int64_t p0, int64_t p1, int64_t p2) { struct BIG r = {p0, p1, p2}; return r; }

/* Writes into its own copy, with a store the compiler keeps; the caller prints its object afterwards. */
int64_t c_byval(struct BIG s) {
  int64_t r = h(h(s.a, s.b), s.c) + MISALIGNED();
  ((volatile struct BIG *)&s)->a = -1;
  return r;
}
/* One letter per variadic argument: i an int64_t, d a double. A variadic function reads every register argument
 * from the integer registers' home slots, so a double among the first four must have travelled there too. */
int64_t c_va(const char *types, ...) {
  va_list ap;
  int64_t acc = 0;
  va_start(ap, types);
  for (const char *t = types; *t; t++)
    acc = h(acc, *t == 'd' ? (int64_t)va_arg(ap, double) : va_arg(ap, int64_t));
  va_end(ap);
  return acc + MISALIGNED();
}
int64_t c_wide(__int128 a, int64_t b, __int128 c) {
  return h(h(h(h((int64_t)a, (int64_t)(a >> 64)), b), (int64_t)c), (int64_t)(c >> 64)) + MISALIGNED();
}
int64_t c_wide_after4(int64_t a, int64_t b, int64_t c, int64_t d, __int128 w, int64_t e) {
  return h(h(h(h(h(h(a, b), c), d), (int64_t)w), (int64_t)(w >> 64)), e) + MISALIGNED();
}
__int128 c_ret_wide(int64_t lo, int64_t hi) { return ((__int128)hi << 64) | (uint64_t)lo; }

/* c_id returns its argument and destroys every volatile register on the way; c_fid does the same for a double.
 * c_home(a, b, c, d) stores its four register arguments in the 32 bytes above its return address, which the
 * caller reserves for it, and returns their hash: a caller that did not reserve them loses what it kept there.
 * c_callee_saved_probe(fn, arg) fills rbx, rbp, rdi, rsi, r12..r15 and all 128 bits of xmm6..xmm15 with
 * sentinels, calls fn(arg), and returns its result, or minus a bit mask of the registers fn did not preserve
 * (bits 0 to 7: rbx rbp rdi rsi r12 r13 r14 r15; bits 8 to 17: xmm6..xmm15).
 * c_sret_probe(fn, buffer, v) calls fn(buffer, v), a function that returns through a hidden pointer, and returns
 * what it left in rax, which the convention says is that pointer. */
__asm__(".text\n"
        ".globl c_id\n"
        "c_id:\n"
        "  movq %rcx, %rax\n"
        "  movabsq $0x5a5a5a5a5a5a5a5a, %rcx\n"
        "  movq %rcx, %rdx\n"
        "  movq %rcx, %r8\n"
        "  movq %rcx, %r9\n"
        "  movq %rcx, %r10\n"
        "  movq %rcx, %r11\n"
        "  movq %rcx, %xmm0\n"
        "  movq %rcx, %xmm1\n"
        "  movq %rcx, %xmm2\n"
        "  movq %rcx, %xmm3\n"
        "  movq %rcx, %xmm4\n"
        "  movq %rcx, %xmm5\n"
        "  ret\n"
        ".globl c_fid\n"
        "c_fid:\n"
        "  movabsq $0x5a5a5a5a5a5a5a5a, %rcx\n"
        "  movq %rcx, %rax\n"
        "  movq %rcx, %rdx\n"
        "  movq %rcx, %r8\n"
        "  movq %rcx, %r9\n"
        "  movq %rcx, %r10\n"
        "  movq %rcx, %r11\n"
        "  movq %rcx, %xmm1\n"
        "  movq %rcx, %xmm2\n"
        "  movq %rcx, %xmm3\n"
        "  movq %rcx, %xmm4\n"
        "  movq %rcx, %xmm5\n"
        "  ret\n"
        ".globl c_home\n"
        "c_home:\n"
        "  movq %rcx, 8(%rsp)\n"
        "  movq %rdx, 16(%rsp)\n"
        "  movq %r8, 24(%rsp)\n"
        "  movq %r9, 32(%rsp)\n"
        "  leaq (%rcx,%rcx,2), %rax\n"
        "  addq %rdx, %rax\n"
        "  leaq (%rax,%rax,2), %rax\n"
        "  addq %r8, %rax\n"
        "  leaq (%rax,%rax,2), %rax\n"
        "  addq %r9, %rax\n"
        "  ret\n"
        ".globl c_sret_probe\n"
        "c_sret_probe:\n"
        "  subq $40, %rsp\n"
        "  movq %rcx, %rax\n"
        "  movq %rdx, %rcx\n"
        "  movq %r8, %rdx\n"
        "  callq *%rax\n"
        "  addq $40, %rsp\n"
        "  ret\n"
        ".globl c_callee_saved_probe\n"
        "c_callee_saved_probe:\n"
        "  pushq %rbx\n"
        "  pushq %rbp\n"
        "  pushq %rdi\n"
        "  pushq %rsi\n"
        "  pushq %r12\n"
        "  pushq %r13\n"
        "  pushq %r14\n"
        "  pushq %r15\n"
        "  subq $200, %rsp\n"
        "  movdqu %xmm6, 32(%rsp)\n"
        "  movdqu %xmm7, 48(%rsp)\n"
        "  movdqu %xmm8, 64(%rsp)\n"
        "  movdqu %xmm9, 80(%rsp)\n"
        "  movdqu %xmm10, 96(%rsp)\n"
        "  movdqu %xmm11, 112(%rsp)\n"
        "  movdqu %xmm12, 128(%rsp)\n"
        "  movdqu %xmm13, 144(%rsp)\n"
        "  movdqu %xmm14, 160(%rsp)\n"
        "  movdqu %xmm15, 176(%rsp)\n"
        "  movabsq $0x1111111111111111, %rbx\n"
        "  movabsq $0x2222222222222222, %rbp\n"
        "  movabsq $0x3333333333333333, %rdi\n"
        "  movabsq $0x4444444444444444, %rsi\n"
        "  movabsq $0x5555555555555555, %r12\n"
        "  movabsq $0x6666666666666666, %r13\n"
        "  movabsq $0x7777777777777777, %r14\n"
        "  movabsq $0x8888888888888888, %r15\n"
        "  movdqu c_xmm_sentinels(%rip), %xmm6\n"
        "  movdqu c_xmm_sentinels+16(%rip), %xmm7\n"
        "  movdqu c_xmm_sentinels+32(%rip), %xmm8\n"
        "  movdqu c_xmm_sentinels+48(%rip), %xmm9\n"
        "  movdqu c_xmm_sentinels+64(%rip), %xmm10\n"
        "  movdqu c_xmm_sentinels+80(%rip), %xmm11\n"
        "  movdqu c_xmm_sentinels+96(%rip), %xmm12\n"
        "  movdqu c_xmm_sentinels+112(%rip), %xmm13\n"
        "  movdqu c_xmm_sentinels+128(%rip), %xmm14\n"
        "  movdqu c_xmm_sentinels+144(%rip), %xmm15\n"
        "  movq %rcx, %rax\n"
        "  movq %rdx, %rcx\n"
        "  callq *%rax\n"
        "  xorl %ecx, %ecx\n"
        "  movabsq $0x1111111111111111, %rdx\n"
        "  cmpq %rdx, %rbx\n"
        "  je 1f\n"
        "  orq $1, %rcx\n"
        "1:\n"
        "  movabsq $0x2222222222222222, %rdx\n"
        "  cmpq %rdx, %rbp\n"
        "  je 1f\n"
        "  orq $2, %rcx\n"
        "1:\n"
        "  movabsq $0x3333333333333333, %rdx\n"
        "  cmpq %rdx, %rdi\n"
        "  je 1f\n"
        "  orq $4, %rcx\n"
        "1:\n"
        "  movabsq $0x4444444444444444, %rdx\n"
        "  cmpq %rdx, %rsi\n"
        "  je 1f\n"
        "  orq $8, %rcx\n"
        "1:\n"
        "  movabsq $0x5555555555555555, %rdx\n"
        "  cmpq %rdx, %r12\n"
        "  je 1f\n"
        "  orq $16, %rcx\n"
        "1:\n"
        "  movabsq $0x6666666666666666, %rdx\n"
        "  cmpq %rdx, %r13\n"
        "  je 1f\n"
        "  orq $32, %rcx\n"
        "1:\n"
        "  movabsq $0x7777777777777777, %rdx\n"
        "  cmpq %rdx, %r14\n"
        "  je 1f\n"
        "  orq $64, %rcx\n"
        "1:\n"
        "  movabsq $0x8888888888888888, %rdx\n"
        "  cmpq %rdx, %r15\n"
        "  je 1f\n"
        "  orq $128, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+0(%rip), %xmm6\n"
        "  pmovmskb %xmm6, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $256, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+16(%rip), %xmm7\n"
        "  pmovmskb %xmm7, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $512, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+32(%rip), %xmm8\n"
        "  pmovmskb %xmm8, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $1024, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+48(%rip), %xmm9\n"
        "  pmovmskb %xmm9, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $2048, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+64(%rip), %xmm10\n"
        "  pmovmskb %xmm10, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $4096, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+80(%rip), %xmm11\n"
        "  pmovmskb %xmm11, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $8192, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+96(%rip), %xmm12\n"
        "  pmovmskb %xmm12, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $16384, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+112(%rip), %xmm13\n"
        "  pmovmskb %xmm13, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $32768, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+128(%rip), %xmm14\n"
        "  pmovmskb %xmm14, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $65536, %rcx\n"
        "1:\n"
        "  pcmpeqb c_xmm_sentinels+144(%rip), %xmm15\n"
        "  pmovmskb %xmm15, %edx\n"
        "  cmpl $0xffff, %edx\n"
        "  je 1f\n"
        "  orq $131072, %rcx\n"
        "1:\n"
        "  testq %rcx, %rcx\n"
        "  je 1f\n"
        "  movq %rcx, %rax\n"
        "  negq %rax\n"
        "1:\n"
        "  movdqu 32(%rsp), %xmm6\n"
        "  movdqu 48(%rsp), %xmm7\n"
        "  movdqu 64(%rsp), %xmm8\n"
        "  movdqu 80(%rsp), %xmm9\n"
        "  movdqu 96(%rsp), %xmm10\n"
        "  movdqu 112(%rsp), %xmm11\n"
        "  movdqu 128(%rsp), %xmm12\n"
        "  movdqu 144(%rsp), %xmm13\n"
        "  movdqu 160(%rsp), %xmm14\n"
        "  movdqu 176(%rsp), %xmm15\n"
        "  addq $200, %rsp\n"
        "  popq %r15\n"
        "  popq %r14\n"
        "  popq %r13\n"
        "  popq %r12\n"
        "  popq %rsi\n"
        "  popq %rdi\n"
        "  popq %rbp\n"
        "  popq %rbx\n"
        "  ret\n");
const uint64_t c_xmm_sentinels[20] = {
    0xa6a6a6a6a6a6a601ULL, 0xb6b6b6b6b6b6b602ULL, 0xa7a7a7a7a7a7a703ULL, 0xb7b7b7b7b7b7b704ULL,
    0xa8a8a8a8a8a8a805ULL, 0xb8b8b8b8b8b8b806ULL, 0xa9a9a9a9a9a9a907ULL, 0xb9b9b9b9b9b9b908ULL,
    0xaaaaaaaaaaaaaa09ULL, 0xbabababababababaULL, 0xababababababab0bULL, 0xbbbbbbbbbbbbbb0cULL,
    0xacacacacacacac0dULL, 0xbcbcbcbcbcbcbc0eULL, 0xadadadadadadad0fULL, 0xbdbdbdbdbdbdbd10ULL,
    0xaeaeaeaeaeaeae11ULL, 0xbebebebebebebe12ULL, 0xafafafafafafaf13ULL, 0xbfbfbfbfbfbfbf14ULL};
int64_t c_id(int64_t x);
double c_fid(double x);
int64_t c_home(int64_t a, int64_t b, int64_t c, int64_t d);
int64_t c_callee_saved_probe(int64_t (*fn)(int64_t), int64_t arg);
void *c_sret_probe(void *fn, void *buffer, int64_t v);

/* The native half. */
int64_t n_mix(int64_t, double, int64_t, double, int64_t, double, int64_t, double, int32_t, float);
int64_t n_fpfirst(double, int64_t, float, int32_t, double, int64_t);
int64_t n_six(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);
int64_t n_seven(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);
int64_t n_s1(struct S1);
int64_t n_s2(struct S2);
int64_t n_s3(struct S3);
int64_t n_s4(struct S4);
int64_t n_s8(struct S8);
int64_t n_d8(struct D8);
int64_t n_fi(struct FI);
int64_t n_ll(struct LL);
int64_t n_dd(struct DD);
int64_t n_big(struct BIG);
int64_t n_after4_s8(int64_t, int64_t, int64_t, int64_t, struct S8);
int64_t n_after4_ll(int64_t, int64_t, int64_t, int64_t, struct LL, int64_t);
int64_t n_pos(double, struct S8, double, struct LL, struct D8, struct BIG, struct S3);
struct S1 n_ret_s1(int8_t);
struct S4 n_ret_s4(int32_t);
struct S8 n_ret_s8(int32_t, int32_t);
struct D8 n_ret_d8(double);
struct FI n_ret_fi(float, int32_t);
struct S3 n_ret_s3(int8_t, int8_t, int8_t);
struct LL n_ret_ll(int64_t, int64_t);
struct DD n_ret_dd(double, double);
struct BIG n_ret_big(int64_t, int64_t, int64_t);
int64_t n_byval(struct BIG s);
int64_t n_callee_saved(int64_t x);
int64_t n_pressure(int64_t x);
int64_t n_align(int64_t x);
int64_t n_shadow(int64_t x);
int64_t n_big_frame(int64_t x);
int64_t n_wide(__int128 a, int64_t b, __int128 c);
int64_t n_wide_after4(int64_t a, int64_t b, int64_t c, int64_t d, __int128 w, int64_t e);
__int128 n_ret_wide(int64_t lo, int64_t hi);
struct LL n_ret_busy(int64_t v);

/* Calls every n_ function and prints one line per result. */
int64_t c_drive(void) {
  {
    printf("%lld\n", (long long)n_mix(-4985647160LL, 332.0, -4962072545LL, 47.5, -4999040500LL, 165.0, -4981842625LL, 28.0, 2522, -168.0f));
  }
  {
    printf("%lld\n", (long long)n_fpfirst(-50.25, -4976609620LL, 451.25f, -31646, -439.75, -4983475135LL));
  }
  {
    printf("%lld\n", (long long)n_six(-4987168575LL, -4961716710LL, -4974328425LL, -4982593635LL, -4998940145LL, -4963179855LL));
  }
  {
    printf("%lld\n", (long long)n_seven(-4965798475LL, -4990050520LL, -4975348100LL, -4974664550LL, -4963220235LL, -4972881325LL, -4986131150LL));
  }
  {
    struct S1 v0 = {-12};
    printf("%lld\n", (long long)n_s1(v0));
  }
  {
    struct S2 v0 = {-220};
    printf("%lld\n", (long long)n_s2(v0));
  }
  {
    struct S3 v0 = {61, -9, 26};
    printf("%lld\n", (long long)n_s3(v0));
  }
  {
    struct S4 v0 = {-75059};
    printf("%lld\n", (long long)n_s4(v0));
  }
  {
    struct S8 v0 = {-28241, -86602};
    printf("%lld\n", (long long)n_s8(v0));
  }
  {
    struct D8 v0 = {321.75};
    printf("%lld\n", (long long)n_d8(v0));
  }
  {
    struct FI v0 = {406.75f, 16241};
    printf("%lld\n", (long long)n_fi(v0));
  }
  {
    struct LL v0 = {-4996687915LL, -4974099015LL};
    printf("%lld\n", (long long)n_ll(v0));
  }
  {
    struct DD v0 = {469.75, 90.75};
    printf("%lld\n", (long long)n_dd(v0));
  }
  {
    struct BIG v0 = {-4997143145LL, -4986184405LL, -4992266350LL};
    printf("%lld\n", (long long)n_big(v0));
  }
  {
    struct S8 v0 = {29423, -24537};
    printf("%lld\n", (long long)n_after4_s8(-4994510665LL, -4988510480LL, -4961202040LL, -4988684850LL, v0));
  }
  {
    struct LL v0 = {-4990535310LL, -4961584820LL};
    printf("%lld\n", (long long)n_after4_ll(-4962460380LL, -4993685960LL, -4969323795LL, -4958079500LL, v0, -4961372455LL));
  }
  {
    struct S8 v0 = {-87724, -82869};
    struct LL v1 = {-4979346720LL, -4990231415LL};
    struct D8 v2 = {436.75};
    struct BIG v3 = {-4975452335LL, -4960583115LL, -4986140790LL};
    struct S3 v4 = {-61, -27, 43};
    printf("%lld\n", (long long)n_pos(344.5, v0, 108.5, v1, v2, v3, v4));
  }
  {
    struct S1 r = n_ret_s1(-57);
    printf("%lld\n", (long long)(int64_t)r.a);
  }
  {
    struct S4 r = n_ret_s4(23185);
    printf("%lld\n", (long long)(int64_t)r.a);
  }
  {
    struct S8 r = n_ret_s8(-17383, 75753);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct D8 r = n_ret_d8(281.0);
    printf("%lld\n", (long long)(int64_t)r.a);
  }
  {
    struct FI r = n_ret_fi(184.25f, 24167);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct S3 r = n_ret_s3(-45, -19, -89);
    printf("%lld\n", (long long)h(h((int64_t)r.a, (int64_t)r.b), (int64_t)r.c));
  }
  {
    struct LL r = n_ret_ll(-4982484340LL, -4959300095LL);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct DD r = n_ret_dd(-133.25, -460.5);
    printf("%lld\n", (long long)h((int64_t)r.a, (int64_t)r.b));
  }
  {
    struct BIG r = n_ret_big(-4976440050LL, -4993009965LL, -4984156960LL);
    printf("%lld\n", (long long)h(h((int64_t)r.a, (int64_t)r.b), (int64_t)r.c));
  }
  {
    struct BIG bv = {7, 8, 9};
    printf("%lld\n", (long long)n_byval(bv));
    printf("%lld\n", (long long)bv.a);
    __int128 w1 = ((__int128)-72623859790382856LL << 64) | (uint64_t)1234605616436508552LL;
    __int128 w2 = ((__int128)841551897964074616LL << 64) | (uint64_t)-8603657889541918976LL;
    printf("%lld\n", (long long)n_wide(w2, 55, w1));
    printf("%lld\n", (long long)n_wide_after4(-1, 2, -3, 4, w1, -88));
    __int128 rw = n_ret_wide(-8603657889541918976LL, 841551897964074616LL);
    printf("%lld\n", (long long)h((int64_t)rw, (int64_t)(rw >> 64)));
    /* The registers a callee keeps: across calls, under pressure, in a frame entered through __chkstk. */
    printf("%lld\n", (long long)c_callee_saved_probe(n_callee_saved, 5));
    printf("%lld\n", (long long)c_callee_saved_probe(n_pressure, 6));
    printf("%lld\n", (long long)c_callee_saved_probe(n_big_frame, 7));
    printf("%lld\n", (long long)c_callee_saved_probe(n_align, 2));
    printf("%lld\n", (long long)n_shadow(12));
    /* A function that returns through a hidden pointer returns that pointer in rax. */
    struct BIG out_big;
    struct LL out_ll;
    printf("%lld\n", (long long)(c_sret_probe((void *)n_ret_big, &out_big, 31) == (void *)&out_big));
    printf("%lld\n", (long long)(c_sret_probe((void *)n_ret_busy, &out_ll, 32) == (void *)&out_ll));
    printf("%lld\n", (long long)h(h(out_big.a, out_ll.a), out_ll.b));
  }
  return MISALIGNED();
}
