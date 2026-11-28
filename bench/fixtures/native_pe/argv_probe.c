/* The command-line probe of the native PE gate (bench/native_pe_exercise.sh). It prints the name `main` was
 * handed in argv[0], without its directory, between angle brackets, then each argument on a line between square
 * brackets, and returns a status computed from its thread-local, a weak function and argc. Linked by the own
 * linker, the name and the arguments are the ones the start code (src/compiler/native/rt/start_windows_x86_64.ir)
 * splits from the command line; linked by the platform linker, they are the C runtime's. The gate starts both
 * with the same command lines, quotes and backslashes among them, and requires the same lines and the same
 * status; and it starts this one with command lines on which the start code's rule for the name and the C
 * runtime's part (command_lines.txt), and requires what the start code's rule gives.
 *
 * It includes nothing and calls kernel32 alone, once through `__imp_` slots and once through a thunk. Its frame
 * is larger than a page, so its prologue calls `__chkstk`, and it uses floating point, so the object names
 * `_fltused`: the three names the start code defines for a program with no C runtime. */

typedef void *HANDLE;
typedef unsigned long DWORD;
typedef int BOOL;

__declspec(dllimport) HANDLE __stdcall GetStdHandle(DWORD);
__declspec(dllimport) BOOL __stdcall WriteFile(HANDLE, const void *, DWORD, DWORD *, void *);
DWORD __stdcall GetCurrentProcessId(void);

/* A freestanding program supplies the memory routines its compiler may call for, as an iyi program's own object does. */
void *memset(void *dest, int value, unsigned long long count) {
  unsigned char *to = dest;
  while (count--) {
    *to++ = (unsigned char)value;
  }
  return dest;
}

static __declspec(thread) int probe_calls = 40;

__attribute__((weak)) int probe_bonus(void) { return 2; }

static void put(HANDLE out, const char *text, DWORD count) {
  DWORD written;
  WriteFile(out, text, count, &written, 0);
}

static DWORD length(const char *text) {
  DWORD count = 0;
  while (text[count]) {
    count++;
  }
  return count;
}

static const char *base_name(const char *path) {
  const char *base = path;
  for (; *path; path++) {
    if (*path == '\\' || *path == '/') {
      base = path + 1;
    }
  }
  return base;
}

int main(int argc, char **argv) {
  volatile char frame[3 * 4096];
  volatile double half = 0.5;
  HANDLE out = GetStdHandle((DWORD)-11);
  frame[0] = '[';
  frame[sizeof frame - 1] = ']';
  put(out, "<", 1);
  put(out, base_name(argv[0]), length(base_name(argv[0])));
  put(out, ">\n", 2);
  for (int i = 1; i < argc; i++) {
    put(out, (const char *)&frame[0], 1);
    put(out, argv[i], length(argv[i]));
    put(out, (const char *)&frame[sizeof frame - 1], 1);
    put(out, "\n", 1);
  }
  probe_calls += probe_bonus();
  return (int)(probe_calls * half) + argc + (GetCurrentProcessId() == 0);
}
