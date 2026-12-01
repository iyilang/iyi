/* TEST STAND-IN, NOT THE RUNTIME. The helpers of bench/fixtures/native_cg/rt_stub.c for x86_64 Windows, so that
 * bench/native_win64_codegen_exercise.sh can link a codegen fixture two ways. Compiled by clang for
 * x86_64-pc-windows-msvc, with no header of the host: it declares what it calls.
 *
 * Plain: freestanding, for the PE executable linker with the natively compiled start code. It calls kernel32 and
 * nothing else. printf takes %d %i %u %ld %lu %lld %llu %c %s %%: what the integer fixtures print.
 * -DRT_CRT: for a link by clang with the C runtime, which then formats everything, %g among it.
 *
 * The fixtures are written for a 64-bit `long`: they print an i64 with %ld. Windows' `long` has 32 bits, so
 * printf reads a 64-bit argument for %ld and %lu here, in both forms. */
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>

typedef void *HANDLE;
__declspec(dllimport) HANDLE GetStdHandle(unsigned long);
__declspec(dllimport) int WriteFile(HANDLE, const void *, unsigned long, unsigned long *, void *);
__declspec(dllimport) void ExitProcess(unsigned);
__declspec(dllimport) HANDLE CreateThread(void *, size_t, unsigned long (*)(void *), void *, unsigned long,
                                          unsigned long *);
__declspec(dllimport) unsigned long WaitForSingleObject(HANDLE, unsigned long);
__declspec(dllimport) int CloseHandle(HANDLE);

#ifdef RT_CRT
int __stdio_common_vfprintf(unsigned long long, void *, const char *, void *, va_list);
void *__acrt_iob_func(unsigned);
int fflush(void *);

/* The C runtime's printf, with each %ld and %lu read as %lld and %llu. */
int printf(const char *fmt, ...) {
  char wide[512];
  int n = 0;
  for (const char *p = fmt; *p && n < 500; p++) {
    wide[n++] = *p;
    if (*p == '%' && p[1] == '%') {
      wide[n++] = *++p;
    } else if (*p == '%' && p[1] == 'l' && p[2] != 'l') {
      wide[n++] = 'l';
    }
  }
  wide[n] = 0;
  va_list ap;
  va_start(ap, fmt);
  int r = __stdio_common_vfprintf(0, __acrt_iob_func(1), wide, 0, ap);
  va_end(ap);
  fflush(__acrt_iob_func(1));
  return r;
}
#else
static char out_buf[4096];
static int out_len;

static void flush_out(void) {
  unsigned long written;
  if (out_len > 0)
    WriteFile(GetStdHandle((unsigned long)-11), out_buf, (unsigned long)out_len, &written, 0);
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
      ExitProcess(97);
    }
  }
  va_end(ap);
  flush_out();
  return 0;
}
#endif

/* A plain forward copy: on overlapping ranges it differs from memmove, so the gate can tell the two apart. */
void __iyi_native_memcpy(void *dst, const void *src, int64_t n) {
  volatile unsigned char *d = dst;
  const unsigned char *s = src;
  for (int64_t i = 0; i < n; i++)
    d[i] = s[i];
}
void __iyi_native_memmove(void *dst, const void *src, int64_t n) {
  volatile unsigned char *d = dst;
  const unsigned char *s = src;
  if ((const unsigned char *)dst < s) {
    for (int64_t i = 0; i < n; i++)
      d[i] = s[i];
  } else {
    for (int64_t i = n; i > 0; i--)
      d[i - 1] = s[i - 1];
  }
}
void __iyi_native_memset(void *dst, int64_t value, int64_t n) {
  volatile unsigned char *d = dst;
  for (int64_t i = 0; i < n; i++)
    d[i] = (unsigned char)value;
}

/* The 128-bit division helpers, by shift and subtract: nothing here divides an __int128 for it. They have C's
 * truncating semantics, as the IR's sdiv, udiv, srem and urem have. clang passes an __int128 by the address of
 * a copy and returns one in xmm0 on this target, which is the convention the native backend calls them by. */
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

/* Runs fn(arg) on a thread of its own and returns what it returns. The loader gives the thread its block of
 * thread-local storage from the image's TLS directory. */
struct fixture_thread {
  int64_t (*fn)(int64_t);
  int64_t arg;
  int64_t result;
};
static unsigned long fixture_thread_entry(void *p) {
  struct fixture_thread *t = p;
  t->result = t->fn(t->arg);
  return 0;
}
int64_t __fixture_run_on_thread(int64_t (*fn)(int64_t), int64_t arg) {
  struct fixture_thread t = {fn, arg, 0};
  HANDLE h = CreateThread(0, 0, fixture_thread_entry, &t, 0, 0);
  if (!h)
    return -1;
  WaitForSingleObject(h, 0xFFFFFFFFu);
  CloseHandle(h);
  return t.result;
}

/* An external global a fixture reads through its address: what `environ` is to the fixtures of other targets. */
static char *fixture_block[1] = {"x"};
char **__fixture_environ = fixture_block;
