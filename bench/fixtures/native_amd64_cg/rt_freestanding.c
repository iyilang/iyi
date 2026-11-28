/* TEST STAND-IN, NOT THE RUNTIME. A libc-free printf and the helpers of bench/fixtures/native_cg/rt_stub.c, so
 * that bench/native_amd64_codegen_exercise.sh can link a codegen fixture with the natively compiled start code
 * through the ELF executable linker, where no libc exists. It is compiled by cc with -ffreestanding and writes
 * through the raw system call. printf takes %d %i %u %ld %lu %lld %llu %c %s %%: what the integer fixtures print.
 * A fixture that prints a double is linked with cc and libc only. A thread is started with clone, on a block of
 * thread-local storage built here from the image's PT_TLS, as the linker lays it out. */
#include <stdarg.h>
#include <stdint.h>

static long sys_write(long fd, const void *buf, long len) {
  long ret;
  __asm__ volatile("syscall" : "=a"(ret) : "a"(1L), "D"(fd), "S"(buf), "d"(len) : "rcx", "r11", "memory");
  return ret;
}

static char out_buf[4096];
static int out_len;

static void flush_out(void) {
  if (out_len > 0)
    sys_write(1, out_buf, out_len);
  out_len = 0;
}

static void put_char(char c) {
  if (out_len == (int)sizeof out_buf)
    flush_out();
  out_buf[out_len++] = c;
}

static void put_unsigned(unsigned long long v) {
  char digits[24];
  int n = 0;
  do {
    digits[n++] = (char)('0' + v % 10);
    v /= 10;
  } while (v);
  while (n)
    put_char(digits[--n]);
}

static void put_signed(long long v) {
  if (v < 0) {
    put_char('-');
    put_unsigned(0ULL - (unsigned long long)v);
  } else {
    put_unsigned((unsigned long long)v);
  }
}

int printf(const char *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  for (const char *p = fmt; *p; p++) {
    if (*p != '%') {
      put_char(*p);
      continue;
    }
    p++;
    int longs = 0;
    while (*p == 'l') {
      longs++;
      p++;
    }
    if (*p == 'd' || *p == 'i') {
      put_signed(longs ? va_arg(ap, long long) : (long long)va_arg(ap, int));
    } else if (*p == 'u') {
      put_unsigned(longs ? va_arg(ap, unsigned long long) : (unsigned long long)va_arg(ap, unsigned int));
    } else if (*p == 'c') {
      put_char((char)va_arg(ap, int));
    } else if (*p == 's') {
      for (const char *s = va_arg(ap, const char *); *s; s++)
        put_char(*s);
    } else if (*p == '%') {
      put_char('%');
    } else {
      /* An unknown conversion ends the program with a status no fixture returns. */
      flush_out();
      __asm__ volatile("syscall" : : "a"(231L), "D"(97L) : "rcx", "r11", "memory");
    }
  }
  va_end(ap);
  flush_out();
  return 0;
}

/* A plain forward copy: on overlapping ranges it differs from memmove, so the gate can tell the two apart. */
void __iyi_native_memcpy(void *dst, const void *src, int64_t n) {
  unsigned char *d = dst;
  const unsigned char *s = src;
  for (int64_t i = 0; i < n; i++)
    d[i] = s[i];
}
void __iyi_native_memmove(void *dst, const void *src, int64_t n) {
  unsigned char *d = dst;
  const unsigned char *s = src;
  if (d < s) {
    for (int64_t i = 0; i < n; i++)
      d[i] = s[i];
  } else {
    for (int64_t i = n; i > 0; i--)
      d[i - 1] = s[i - 1];
  }
}
void __iyi_native_memset(void *dst, int64_t value, int64_t n) {
  unsigned char *d = dst;
  for (int64_t i = 0; i < n; i++)
    d[i] = (unsigned char)value;
}

/* The 128-bit division helpers, by shift and subtract: there is no libgcc here to divide an __int128. They have
 * C's truncating semantics, as the IR's sdiv, udiv, srem and urem have. */
typedef unsigned __int128 u128;
static u128 udivmod(u128 a, u128 b, u128 *rem) {
  u128 q = 0, r = 0;
  for (int i = 127; i >= 0; i--) {
    r = (r << 1) | ((a >> i) & 1);
    if (r >= b) {
      r -= b;
      q |= (u128)1 << i;
    }
  }
  *rem = r;
  return q;
}
u128 __iyi_native_udivti3(u128 a, u128 b) {
  u128 r;
  return udivmod(a, b, &r);
}
u128 __iyi_native_umodti3(u128 a, u128 b) {
  u128 r;
  udivmod(a, b, &r);
  return r;
}
__int128 __iyi_native_divti3(__int128 a, __int128 b) {
  u128 r, q = udivmod(a < 0 ? 0 - (u128)a : (u128)a, b < 0 ? 0 - (u128)b : (u128)b, &r);
  return (__int128)((a < 0) != (b < 0) ? 0 - q : q);
}
__int128 __iyi_native_modti3(__int128 a, __int128 b) {
  u128 r;
  udivmod(a < 0 ? 0 - (u128)a : (u128)a, b < 0 ? 0 - (u128)b : (u128)b, &r);
  return (__int128)(a < 0 ? 0 - r : r);
}

int32_t __fixture_negative(void) { return -1; }
int32_t __fixture_call_byte(int32_t (*fn)(uint8_t)) { return fn(128); }
uint64_t __fixture_argbits(uint64_t value) { return value; }
uint64_t __fixture_signbits(uint64_t value) { return (uint32_t)value; }

/* Runs fn(arg) on a thread of its own and returns what it returns, as rt_stub.c's does with pthread_create. Here
 * nothing makes the thread's block of thread-local storage but this file: variant II of the ELF TLS ABI, so the
 * block of p_memsz bytes, rounded up to its alignment, ends at the thread pointer, the initialised part is copied
 * from the image, the rest is zero, and the word at the thread pointer holds the thread pointer. One thread at a
 * time: the stack and the block are static. */
extern char __ehdr_start[] __attribute__((visibility("hidden")));
extern char __iyi_tdata_start[] __attribute__((visibility("hidden")));
extern char __iyi_tdata_end[] __attribute__((visibility("hidden")));

struct fixture_thread {
  int64_t (*fn)(int64_t);
  int64_t arg;
  int64_t result;
  volatile int64_t done;
};

void fixture_thread_main(struct fixture_thread *t) {
  t->result = t->fn(t->arg);
  __atomic_store_n(&t->done, 1, __ATOMIC_SEQ_CST);
}

/* fixture_clone(stack, thread pointer): clone(CLONE_VM | CLONE_FS | CLONE_FILES | CLONE_SIGHAND | CLONE_THREAD |
 * CLONE_SYSVSEM | CLONE_SETTLS). The child finds its fixture_thread on its stack, runs it and ends with exit. */
__asm__(".text\n"
        ".type fixture_clone,@function\n"
        "fixture_clone:\n"
        "  movq %rsi, %r8\n"
        "  movq %rdi, %rsi\n"
        "  movq $0xD0F00, %rdi\n"
        "  xorq %rdx, %rdx\n"
        "  xorq %r10, %r10\n"
        "  movq $56, %rax\n"
        "  syscall\n"
        "  testq %rax, %rax\n"
        "  jnz 1f\n"
        "  popq %rdi\n"
        "  call fixture_thread_main\n"
        "  movq $60, %rax\n"
        "  xorq %rdi, %rdi\n"
        "  syscall\n"
        "1:\n"
        "  ret\n");
long fixture_clone(void *stack, void *thread_pointer);

static char thread_stack[65536] __attribute__((aligned(16)));
static char thread_tls[8192];

int64_t __fixture_run_on_thread(int64_t (*fn)(int64_t), int64_t arg) {
  uint64_t memsz = 0, align = 1;
  uint64_t phoff = *(uint64_t *)(__ehdr_start + 32);
  uint16_t phnum = *(uint16_t *)(__ehdr_start + 56);
  for (uint16_t i = 0; i < phnum; i++) {
    char *ph = __ehdr_start + phoff + (uint64_t)i * 56;
    if (*(uint32_t *)ph == 7) {
      memsz = *(uint64_t *)(ph + 40);
      align = *(uint64_t *)(ph + 48);
    }
  }
  if (align == 0)
    align = 1;
  uint64_t size = (memsz + align - 1) & ~(align - 1);
  /* The block starts at a multiple of the segment's alignment, found here: where the static buffer lies is the
   * linker's business, as a mapping's address is the kernel's for the runtime. */
  char *block = (char *)(((uint64_t)thread_tls + align - 1) & ~(align - 1));
  if (align > 4096 || (uint64_t)(block - thread_tls) + size + 64 > sizeof thread_tls)
    return -1;
  char *tp = block + size;
  uint64_t filled = (uint64_t)(__iyi_tdata_end - __iyi_tdata_start);
  for (uint64_t i = 0; i < size; i++)
    block[i] = i < filled ? __iyi_tdata_start[i] : 0;
  *(uint64_t *)tp = (uint64_t)tp;
  struct fixture_thread t = {fn, arg, 0, 0};
  /* The child pops the record's address and then calls: the stack is a multiple of 16 at that call. */
  void **top = (void **)(thread_stack + sizeof thread_stack - 8);
  *top = &t;
  if (fixture_clone(top, tp) < 0)
    return -1;
  while (!__atomic_load_n(&t.done, __ATOMIC_SEQ_CST))
    __asm__ volatile("syscall" : : "a"(24L) : "rcx", "r11", "memory");
  return t.result;
}
