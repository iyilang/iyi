/* The arguments, a table of functions, zero data and a file-local name: linked with bench/fixtures/native_wasm/link_other.c. */
typedef __SIZE_TYPE__ size_t;
typedef struct { const char *p; size_t n; } iov;
int fd_write(int, const iov *, size_t, size_t *) __attribute__((import_module("wasi_snapshot_preview1"), import_name("fd_write")));
int other(int);
static size_t length(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void print(const char *s) { iov v = {s, length(s)}; size_t w; fd_write(1, &v, 1, &w); }
int counts[300];
const char *names[] = {"zero", "one", "two"};
static int twice(int x) { return 2 * x; }
static int thrice(int x) { return 3 * x; }
int (*ops[])(int) = {twice, thrice};
int never_called[100] = {1, 2, 3};
int never(int x) { return never_called[x]; }
int main(int argc, char **argv) {
  long sum = 0;
  for (int i = 1; i < argc; i++) for (char *p = argv[i]; *p; p++) sum += i * *p;
  if (argc < 6) for (int i = 1; i < argc; i++) { print(argv[i]); print("\n"); }
  if (argv[argc]) return 99;
  if (!argv[0][0]) return 98;
  counts[299] = argc;
  print(names[argc % 3]);
  print("\n");
  return (ops[argc & 1](argc) + counts[5] + other(argc) + (int)(sum % 50)) % 100;
}
