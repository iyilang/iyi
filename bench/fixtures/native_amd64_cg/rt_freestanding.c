/* TEST STAND-IN, NOT THE RUNTIME. A libc-free printf and the helpers of bench/fixtures/native_cg/rt_stub.c, so
 * that bench/native_amd64_codegen_exercise.sh can link a codegen fixture with the natively compiled start code
 * through the ELF executable linker, where no libc exists. It is compiled by cc with -ffreestanding and writes
 * through the raw system call. printf takes %d %i %u %ld %lu %lld %llu %c %s %%: what the integer fixtures print.
 * A fixture that prints a double, or starts a thread, is linked with cc and libc only. */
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
