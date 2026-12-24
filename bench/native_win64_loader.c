/* Runs x86_64 Windows code on Linux, for bench/native_code_flow.py --target win64. The object the back end wrote is read into
 * memory below 2 GB, its relocations are applied, and every name it does not define is taken from the program: a function through
 * a jump, a global by its address (the program is linked without PIE). The code is entered with the Windows convention, and the
 * registers that convention keeps, general and vector, hold known values while it runs. */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

typedef int64_t (*fn)(void);
extern fn table[];
extern int const count_of, first;
struct outside { char const *name; void *at; int data; };
extern struct outside const outsides[];

static uint16_t half(uint8_t const *p) { uint16_t v; memcpy(&v, p, 2); return v; }
static uint32_t word(uint8_t const *p) { uint32_t v; memcpy(&v, p, 4); return v; }
static void __attribute__((noreturn)) stop(char const *what, char const *name) { printf("loader: %s %s\n", what, name); fflush(stdout); _exit(4); }

/* A page at a time, as Windows grows a stack; rax holds the size and is kept. */
__asm__(".text\n.globl win64_chkstk\nwin64_chkstk:\n push %rcx\n push %rax\n lea 24(%rsp),%rcx\n1: cmp $4096,%rax\n jb 2f\n sub $4096,%rcx\n orb $0,(%rcx)\n sub $4096,%rax\n jmp 1b\n"
        "2: sub %rax,%rcx\n orb $0,(%rcx)\n pop %rax\n pop %rcx\n ret\n");
void win64_chkstk(void);

static uint8_t *image, *symbols, *names, *thunk;
static uint8_t *section_at[4096];
static char const *symbol_name(uint32_t k) {
  static char kept[9];
  uint8_t *s = symbols + 18 * k;
  if (!word(s)) return (char const *)names + word(s + 4);
  memcpy(kept, s, 8);
  return kept;
}
static uint8_t *outside(char const *name) {
  if (!strcmp(name, "__chkstk")) goto chkstk;
  for (struct outside const *o = outsides; o->name; o++) if (!strcmp(name, o->name)) {
    if (o->data) return o->at;
    uint8_t *p = thunk; thunk += 16;
    memcpy(p, "\xff\x25\0\0\0\0", 6); memcpy(p + 6, &o->at, 8);
    return p;
  }
  stop("no definition of", name);
chkstk:;
  uint8_t *p = thunk; void *at = (void *)win64_chkstk; thunk += 16;
  memcpy(p, "\xff\x25\0\0\0\0", 6); memcpy(p + 6, &at, 8);
  return p;
}
static uint8_t *symbol_at(uint32_t k) {
  uint8_t *s = symbols + 18 * k; int16_t section = half(s + 12);
  if (section > 0) return section_at[section] + word(s + 8);
  if (section < 0) stop("an absolute symbol", symbol_name(k));
  return outside(symbol_name(k));
}

void load_program(char const *path) {
  struct stat st; int fd = open(path, O_RDONLY);
  if (fd < 0 || fstat(fd, &st)) stop("cannot read", path);
  uint8_t *file = mmap(0, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
  int sections = half(file + 2); uint8_t *headers = file + 20 + half(file + 16);
  symbols = file + word(file + 8); names = symbols + 18 * (uint64_t)word(file + 12);
  uint64_t size = 1 << 20;
  for (int k = 0; k < sections; k++) size += (word(headers + 40 * k + 16) + word(headers + 40 * k + 8) + 8191) & ~4095ull;
  image = mmap(0, size, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS | MAP_32BIT, -1, 0);
  if (image == MAP_FAILED || sections > 4000) stop("no room for", path);
  thunk = image; uint8_t *p = image + (1 << 20);
  for (int k = 0; k < sections; k++) {
    uint8_t *h = headers + 40 * k;
    section_at[k + 1] = p;
    if (!(word(h + 36) & 0x80)) memcpy(p, file + word(h + 20), word(h + 16));
    p += (word(h + 16) + word(h + 8) + 4095) & ~4095ull;
  }
  for (int k = 0; k < sections; k++) {
    uint8_t *h = headers + 40 * k, *r = file + word(h + 24); int relocations = half(h + 32);
    if (!memcmp(h, ".pdata", 6) || !memcmp(h, ".xdata", 6) || !memcmp(h, ".debug", 6)) continue;
    int from = 0;
    if (word(h + 36) & 0x01000000) { relocations = word(r); from = 1; }
    for (int j = from; j < relocations; j++) {
      uint8_t *at = section_at[k + 1] + word(r + 10 * j); uint32_t symbol = word(r + 10 * j + 4); int type = half(r + 10 * j + 8);
      static uint32_t last = ~0u; static uint8_t *last_to;
      uint8_t *to = symbol == last ? last_to : symbol_at(symbol);
      last = symbol; last_to = to;
      if (type == 1) { uint64_t v; memcpy(&v, at, 8); v += (uint64_t)to; memcpy(at, &v, 8); }
      else if (type >= 4 && type <= 9) {
        int64_t v = (int32_t)word(at) + (int64_t)(to - (at + type)); int32_t n = (int32_t)v;
        if (v != n) stop("out of reach:", symbol_name(symbol));
        memcpy(at, &n, 4);
      } else stop("a relocation of another type against", symbol_name(symbol));
    }
  }
  uint32_t total = word(file + 12);
  for (uint32_t k = 0; k < total; k += 1 + symbols[18 * k + 17]) {
    char const *name = symbol_name(k); char *end; long seed;
    if (!half(symbols + 18 * k + 12) || name[0] != 'f' || name[1] < '0' || name[1] > '9') continue;
    seed = strtol(name + 1, &end, 10) - first;
    if (!*end && seed >= 0 && seed < count_of) table[seed] = (fn)symbol_at(k);
  }
  for (int k = 0; k < count_of; k++) if (!table[k]) stop("the object lacks a function of", path);
}

/* win64_enter(f, a, b, c, d, m, g, after): f(a, b, c, d, g, m), Windows', with the kept registers known before and written to
 * after[0..7], the distance the stack moved to after[8], and xmm6 to xmm15 to after[9..]. */
__asm__(".text\n.globl win64_enter\nwin64_enter:\n push %rbx\n push %rbp\n push %r12\n push %r13\n push %r14\n push %r15\n mov 56(%rsp),%rax\n push %rax\n sub $64,%rsp\n"
        " mov %rdi,%rax\n mov %r9,40(%rsp)\n movsd %xmm0,32(%rsp)\n mov %r8,%r9\n mov %rcx,%r8\n mov %rsi,%rcx\n"
        " mov win64_marks+0(%rip),%rbx\n mov win64_marks+8(%rip),%r12\n mov win64_marks+16(%rip),%r13\n mov win64_marks+24(%rip),%r14\n mov win64_marks+32(%rip),%r15\n mov win64_marks+40(%rip),%rsi\n mov win64_marks+48(%rip),%rdi\n"
        " movdqu win64_marks(%rip),%xmm6\n movdqu win64_marks+2(%rip),%xmm7\n movdqu win64_marks+4(%rip),%xmm8\n movdqu win64_marks+6(%rip),%xmm9\n movdqu win64_marks+8(%rip),%xmm10\n"
        " movdqu win64_marks+10(%rip),%xmm11\n movdqu win64_marks+12(%rip),%xmm12\n movdqu win64_marks+14(%rip),%xmm13\n movdqu win64_marks+16(%rip),%xmm14\n movdqu win64_marks+18(%rip),%xmm15\n"
        " mov %rsp,%rbp\n call *%rax\n mov 64(%rsp),%rcx\n mov %rbx,(%rcx)\n mov %r12,8(%rcx)\n mov %r13,16(%rcx)\n mov %r14,24(%rcx)\n mov %r15,32(%rcx)\n mov %rsi,40(%rcx)\n mov %rdi,48(%rcx)\n"
        " mov %rsp,%rdx\n sub %rbp,%rdx\n mov %rdx,56(%rcx)\n"
        " movdqu %xmm6,72(%rcx)\n movdqu %xmm7,88(%rcx)\n movdqu %xmm8,104(%rcx)\n movdqu %xmm9,120(%rcx)\n movdqu %xmm10,136(%rcx)\n movdqu %xmm11,152(%rcx)\n movdqu %xmm12,168(%rcx)\n movdqu %xmm13,184(%rcx)\n movdqu %xmm14,200(%rcx)\n movdqu %xmm15,216(%rcx)\n"
        " add $72,%rsp\n pop %r15\n pop %r14\n pop %r13\n pop %r12\n pop %rbp\n pop %rbx\n ret\n");
int64_t win64_enter(fn f, int64_t a, int64_t b, int64_t c, int64_t d, uint8_t *m, double g, uint64_t *after);
uint64_t const win64_marks[7] = {0x1badb002deadbeef, 0x2badb102deadbeef, 0x3badb202deadbeef, 0x4badb302deadbeef, 0x5badb402deadbeef, 0x6badb502deadbeef, 0x7badb602deadbeef};

int64_t win64_checked(fn f, int64_t a, int64_t b, int32_t c, int32_t d, double g, uint8_t *m, void (*wrong)(char const *)) {
  uint64_t after[32];
  int64_t r = win64_enter(f, a, b, c, d, m, g, after);
  if (after[7]) wrong("the frame register or the stack pointer changed");
  for (int k = 0; k < 7; k++) if (after[k] != win64_marks[k]) wrong("a callee-saved register changed");
  for (int k = 0; k < 10; k++) if (memcmp(after + 9 + 2 * k, (uint8_t const *)win64_marks + 2 * k, 16)) wrong("a callee-saved vector register changed");
  return r;
}
