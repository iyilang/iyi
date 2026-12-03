/* The clang-compiled half of the Windows unwind probe (bench/native_win64_codegen_exercise.sh). The frames of
 * win64_unwind.ir, compiled by the native backend, stand between main and c_innermost here, and the system's
 * unwinder walks them by the .pdata and .xdata the native backend wrote.
 *
 * Plain (freestanding, for the PE executable linker and for the C runtime alike): RtlCaptureStackBackTrace walks
 * the stack, and each return address it finds in a native frame must be the one the frame-pointer chain holds,
 * which the native prologue builds without the unwind data.
 * -DUNWIND_FULL (with <windows.h>, linked with the C runtime): RtlLookupFunctionEntry and RtlVirtualUnwind walk
 * from the innermost frame out to a caller that filled every callee-saved register with a sentinel, and the
 * registers the unwinder restores on the way must be those sentinels, all 128 bits of xmm6..xmm15 among them;
 * and an exception raised in the innermost frame is caught in main, through the four native frames. */
#include <stdint.h>

#ifdef UNWIND_FULL
#include <windows.h>
#else
__declspec(dllimport) unsigned short RtlCaptureStackBackTrace(unsigned long, unsigned long, void **, unsigned long *);
#endif

int printf(const char *, ...);
int64_t n_inner(int64_t x);
int64_t n_mid(int64_t x);
int64_t n_huge(int64_t x);
int64_t n_outer(int64_t x);

/* c_frame returns the caller's rbp. c_unwind_stub(fn, arg) fills rbx, rbp, rdi, rsi, r12..r15 and xmm6..xmm15
 * with sentinels, records its stack pointer and calls fn(arg); c_unwind_stub_return is the return address of
 * that call. */
__asm__(".text\n"
        ".globl c_frame\n"
        "c_frame:\n"
        "  movq %rbp, %rax\n"
        "  ret\n"
        ".globl c_unwind_stub\n"
        "c_unwind_stub:\n"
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
        "  movdqu c_unwind_sentinels(%rip), %xmm6\n"
        "  movdqu c_unwind_sentinels+16(%rip), %xmm7\n"
        "  movdqu c_unwind_sentinels+32(%rip), %xmm8\n"
        "  movdqu c_unwind_sentinels+48(%rip), %xmm9\n"
        "  movdqu c_unwind_sentinels+64(%rip), %xmm10\n"
        "  movdqu c_unwind_sentinels+80(%rip), %xmm11\n"
        "  movdqu c_unwind_sentinels+96(%rip), %xmm12\n"
        "  movdqu c_unwind_sentinels+112(%rip), %xmm13\n"
        "  movdqu c_unwind_sentinels+128(%rip), %xmm14\n"
        "  movdqu c_unwind_sentinels+144(%rip), %xmm15\n"
        "  movq %rcx, %rax\n"
        "  movq %rdx, %rcx\n"
        "  movq %rsp, c_unwind_stub_rsp(%rip)\n"
        "  callq *%rax\n"
        ".globl c_unwind_stub_return\n"
        "c_unwind_stub_return:\n"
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
const uint64_t c_unwind_sentinels[20] = {
    0xa6a6a6a6a6a6a601ULL, 0xb6b6b6b6b6b6b602ULL, 0xa7a7a7a7a7a7a703ULL, 0xb7b7b7b7b7b7b704ULL,
    0xa8a8a8a8a8a8a805ULL, 0xb8b8b8b8b8b8b806ULL, 0xa9a9a9a9a9a9a907ULL, 0xb9b9b9b9b9b9b908ULL,
    0xaaaaaaaaaaaaaa09ULL, 0xbabababababababaULL, 0xababababababab0bULL, 0xbbbbbbbbbbbbbb0cULL,
    0xacacacacacacac0dULL, 0xbcbcbcbcbcbcbc0eULL, 0xadadadadadadad0fULL, 0xbdbdbdbdbdbdbd10ULL,
    0xaeaeaeaeaeaeae11ULL, 0xbebebebebebebe12ULL, 0xafafafafafafaf13ULL, 0xbfbfbfbfbfbfbf14ULL};
uint64_t c_unwind_stub_rsp;
extern char c_unwind_stub_return[];
void *c_frame(void);
int64_t c_unwind_stub(int64_t (*fn)(int64_t), int64_t arg);

static int mode;
static int matched;

#ifdef UNWIND_FULL
static int walk_native[4];
static int walk_order;
static int walk_return;
static int walk_stack;
static uint64_t walk_mask;

/* Unwinds from here to c_unwind_stub's frame. Each frame's function is the one its .pdata row names; a frame
 * with no row is a leaf. */
static __attribute__((noinline)) void walk_registers(void) {
  CONTEXT ctx;
  int seen = 0;
  RtlCaptureContext(&ctx);
  walk_order = 1;
  for (int k = 0; k < 16 && (char *)ctx.Rip != c_unwind_stub_return; k++) {
    DWORD64 base = 0, establisher = 0;
    void *handler_data = 0;
    PRUNTIME_FUNCTION row = RtlLookupFunctionEntry(ctx.Rip, &base, 0);
    if (!row) {
      ctx.Rip = *(DWORD64 *)ctx.Rsp;
      ctx.Rsp += 8;
      continue;
    }
    DWORD64 start = base + row->BeginAddress;
    int which = start == (DWORD64)n_inner ? 0 : start == (DWORD64)n_mid ? 1 : start == (DWORD64)n_huge ? 2 : start == (DWORD64)n_outer ? 3 : -1;
    if (which >= 0) {
      walk_native[which]++;
      if (which != seen)
        walk_order = 0;
      seen++;
    }
    RtlVirtualUnwind(UNW_FLAG_NHANDLER, base, ctx.Rip, row, &ctx, &handler_data, &establisher, 0);
  }
  walk_return = (char *)ctx.Rip == c_unwind_stub_return;
  walk_stack = ctx.Rsp == c_unwind_stub_rsp;
  walk_mask = 0;
  if (ctx.Rbx != 0x1111111111111111ULL) walk_mask |= 1;
  if (ctx.Rbp != 0x2222222222222222ULL) walk_mask |= 2;
  if (ctx.Rdi != 0x3333333333333333ULL) walk_mask |= 4;
  if (ctx.Rsi != 0x4444444444444444ULL) walk_mask |= 8;
  if (ctx.R12 != 0x5555555555555555ULL) walk_mask |= 16;
  if (ctx.R13 != 0x6666666666666666ULL) walk_mask |= 32;
  if (ctx.R14 != 0x7777777777777777ULL) walk_mask |= 64;
  if (ctx.R15 != 0x8888888888888888ULL) walk_mask |= 128;
  for (int k = 0; k < 10; k++) {
    M128A *x = &ctx.Xmm6 + k;
    if (x->Low != c_unwind_sentinels[2 * k] || (uint64_t)x->High != c_unwind_sentinels[2 * k + 1])
      walk_mask |= 256ULL << k;
  }
}
#endif

/* The innermost frame. `fp` is n_inner's rbp: fp[0] is its saved rbp, n_mid's frame base, and fp[1] its return
 * address, and so on up the chain: n_mid, n_huge, n_outer. */
__attribute__((noinline)) int64_t c_innermost(void **fp, int64_t x) {
  if (mode == 0) {
    void *frames[12];
    void *want[5];
    unsigned short n = RtlCaptureStackBackTrace(0, 12, frames, 0);
    void **up = (void **)fp[0];
    want[0] = __builtin_return_address(0);
    want[1] = fp[1];
    want[2] = up[1];
    up = (void **)up[0];
    want[3] = up[1];
    up = (void **)up[0];
    want[4] = up[1];
    matched = 0;
    for (int first = 0; first + 4 < n; first++) {
      if (frames[first] != want[0])
        continue;
      for (int k = 0; k < 5; k++)
        matched += frames[first + k] == want[k];
      break;
    }
  }
#ifdef UNWIND_FULL
  if (mode == 1)
    walk_registers();
  if (mode == 2)
    RaiseException(0xE0000001UL, 0, 0, 0);
#endif
  return x * 2;
}

int main(void) {
  mode = 0;
  int64_t r = n_outer(5);
  printf("backtrace: %d return addresses of 5 match the frame-pointer chain\n", matched);
  printf("result %lld\n", (long long)r);
#ifdef UNWIND_FULL
  mode = 1;
  r = c_unwind_stub(n_outer, 5);
  printf("virtual unwind: n_inner %d, n_mid %d, n_huge %d, n_outer %d, innermost first %d\n", walk_native[0],
         walk_native[1], walk_native[2], walk_native[3], walk_order);
  printf("virtual unwind: return address %d, stack pointer %d, callee-saved register mask %lld\n", walk_return,
         walk_stack, (long long)walk_mask);
  printf("result %lld\n", (long long)r);
  mode = 2;
  volatile int caught = 0;
  volatile unsigned long code = 0;
  __try {
    r = n_outer(5);
  } __except (code = GetExceptionCode(), EXCEPTION_EXECUTE_HANDLER) {
    caught = 1;
  }
  printf("exception: caught through the native frames %d, its code %d\n", (int)caught, code == 0xE0000001UL);
  mode = 0;
  printf("result %lld\n", (long long)n_outer(6));
#endif
  return 0;
}
