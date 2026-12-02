/* asm_rt.ir written in C (bench/native_amd64_codegen_exercise.sh), with the same templates given to the system
 * assembler: this prints what the native program must print. Edit the two files together. */
#include <stdint.h>
#include <stdio.h>

static int64_t cell;
static char bytes[4] = {'a', 'b', 'c', 'd'};
static uint64_t stack[64] __attribute__((aligned(16)));
static uint64_t main_sp, co_sp;
static int64_t seen;
static int64_t spill[6];
static int64_t wide[2] __attribute__((aligned(16))) = {5, 6};

__attribute__((naked, noinline, used)) static void n_switch(uint64_t *from, uint64_t *to) {
  __asm__("pushq %rdi; pushq %rbx; pushq %rbp; pushq %r12; pushq %r13; pushq %r14; pushq %r15; movq %rsp, (%rdi); "
          "movq (%rsi), %rsp; popq %r15; popq %r14; popq %r13; popq %r12; popq %rbp; popq %rbx; popq %rdi; retq");
}

__attribute__((noinline)) static void co_entry(int64_t arg) {
  seen = arg * 2;
  n_switch(&co_sp, &main_sp);
  __builtin_unreachable();
}

__attribute__((noinline)) static int64_t n_coroutine(int64_t arg) {
  stack[53] = (uint64_t)arg;
  stack[54] = (uint64_t)(uintptr_t)co_entry;
  co_sp = (uint64_t)(uintptr_t)&stack[47];
  n_switch(&main_sp, &co_sp);
  return seen;
}

static int64_t n_stack_pointer(void) {
  uint64_t sp;
  __asm__("movq %%rsp, %0" : "=r"(sp));
  return (sp & 7) == 0 && sp != 0;
}

static int64_t n_thread_pointer(void) {
  uint64_t tp;
  __asm__("movq %%fs:0, %0" : "=r"(tp));
  return *(uint64_t *)tp == tp;
}

static int64_t n_rip_relative(void) {
  int64_t *a;
  __asm__("leaq cell(%%rip), %0" : "=r"(a));
  return a == &cell;
}

static int64_t n_stores(void) {
  int64_t dst = -1;
  char *d = (char *)&dst;
  __asm__ volatile("movb (%1), %%al; movb %%al, (%0)" : : "r"(d + 1), "r"(bytes + 2) : "rax", "memory");
  __asm__ volatile("movb $0, (%0)" : : "r"(d + 3) : "memory");
  int64_t first = dst;
  cell = 77;
  __asm__ volatile("movq $0, (%0)" : : "r"(&cell) : "memory");
  return first + cell;
}

static int64_t n_spill(void) {
  int64_t r15;
  spill[5] = -99;
  __asm__ volatile("movq %%r15, %0" : "=r"(r15));
  __asm__ volatile("movq %%rbx, 0(%0); movq %%rbp, 8(%0); movq %%r12, 16(%0); movq %%r13, 24(%0); movq %%r14, 32(%0); "
                   "movq %%r15, 40(%0)" : : "D"(spill) : "memory");
  return spill[5] == r15;
}

__attribute__((naked, noinline)) static int64_t n_forward(int64_t x) {
  __asm__("testq %rdi, %rdi; jnz 1f; movq $10, %rax; retq; 1:; movq $20, %rax; retq");
}

__attribute__((naked, noinline)) static int64_t n_backward(int64_t n) {
  __asm__("movq $0, %rax; 1:; addq $3, %rax; subq $1, %rdi; jnz 1b; retq");
}

__attribute__((naked, noinline)) static int64_t n_through(int64_t (*fn)(int64_t), int64_t x) {
  __asm__("pushq %rbx; movq %rsp, %rbx; andq $-16, %rsp; movq %rdi, %rax; movq %rsi, %rdi; callq *%rax; "
          "movq %rbx, %rsp; popq %rbx; retq");
}

static int64_t n_cpuid(void) {
  uint64_t leaf, features;
  __asm__("cpuid" : "=a"(leaf), "=c"(features) : "a"(0UL), "c"(0UL) : "rbx", "rdx");
  return (leaf & 4294967295UL) >= 1;
}

static int64_t n_has_fma(void) {
  uint64_t leaf, features;
  __asm__("cpuid" : "=a"(leaf), "=c"(features) : "a"(1UL), "c"(0UL) : "rbx", "rdx");
  if ((features & 134221824UL) != 134221824UL)
    return 0;
  uint64_t low, high;
  __asm__("xgetbv" : "=a"(low), "=d"(high) : "c"(0UL));
  return (low & 6) == 6;
}

/* No target attribute on these two: the assembler takes the statement as written, and an attribute would let
 * the compiler use the extension for the rest of the function, on a processor that may not have it. */
static int64_t n_floor(double v) {
  double f;
  __asm__("roundsd $9, %1, %0" : "=x"(f) : "x"(v));
  return (int64_t)f;
}

static int64_t n_fma(double a, double b, double c) {
  if (n_has_fma()) {
    __asm__("vfmadd213sd %2, %1, %0" : "+x"(a) : "x"(b), "x"(c));
    return (int64_t)a;
  }
  return (int64_t)(a * b + c);
}

static int64_t n_movups(void) {
  __asm__ volatile("movups (%0), %%xmm0" : : "r"(wide) : "xmm0");
  return wide[0];
}

static int64_t n_four(int64_t a, int64_t b, int64_t c) {
  int64_t r;
  __asm__("movq %1, %0; movq $1000, %%rax; addq %2, %0; addq %3, %0; addq %%rax, %0" : "=&r"(r) : "r"(a), "r"(b), "r"(c) : "rax");
  return r;
}

__attribute__((noinline)) static int64_t n_named(int64_t a, int64_t b, int64_t c, int64_t d, int64_t e) {
  register int64_t ra __asm__("r12") = a;
  register int64_t rb __asm__("r13") = b;
  register int64_t rc __asm__("r14") = c;
  register int64_t rd __asm__("r15") = d;
  int64_t r;
  __asm__("movq %%r12, %%rax; addq %%rax, %%rax; addq %%rax, %%rax; addq %%rax, %%rax; addq %%rax, %%rax; addq %%r13, %%rax; "
          "addq %%rax, %%rax; addq %%rax, %%rax; addq %%rax, %%rax; addq %%rax, %%rax; addq %%r14, %%rax; addq %%rax, %%rax; "
          "addq %%rax, %%rax; addq %%rax, %%rax; addq %%rax, %%rax; addq %%r15, %%rax; addq %%rax, %%rax; addq %%rax, %%rax; "
          "addq %%rax, %%rax; addq %%rax, %%rax; addq %%rbx, %%rax"
          : "=a"(r) : "r"(ra), "r"(rb), "r"(rc), "r"(rd), "b"(e));
  return r;
}

__attribute__((noinline)) static int64_t n_named_caller(int64_t x) {
  int64_t v1 = x * 3, v2 = x * 5, v3 = x * 7, v4 = x * 11, v5 = x * 13;
  int64_t r = n_named(1, 2, 3, 4, 5);
  return (v1 + v2 * 2 + v3 * 3 + v4 * 4 + v5 * 5) * 1000000 + r;
}

int main(void) {
  printf("%ld\n", n_coroutine(21));
  printf("%ld\n", n_stack_pointer());
  printf("%ld\n", n_thread_pointer());
  printf("%ld\n", n_rip_relative());
  printf("%ld\n", n_stores());
  printf("%ld\n", n_spill());
  printf("%ld\n", n_forward(0));
  printf("%ld\n", n_forward(5));
  printf("%ld\n", n_backward(7));
  printf("%ld\n", n_through(n_backward, 9));
  printf("%ld\n", n_cpuid());
  printf("%ld\n", n_floor(2.5));
  printf("%ld\n", n_floor(-2.5));
  printf("%ld\n", n_fma(2.0, 3.0, 4.0));
  printf("%ld\n", n_movups());
  printf("%ld\n", n_four(1, 20, 300));
  printf("%ld\n", n_named_caller(7));
  return 0;
}
