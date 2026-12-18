/* The cc-compiled half of the atomics fixture (bench/native_amd64_codegen_exercise.sh): four threads run one
 * function of atomic.ir on one cell at once, and one thread loses an exchange it is made to lose. atomic_twin.c is
 * atomic.ir written in C: linked with this file it prints what the native program must print. */
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <sys/mman.h>

struct race {
  void (*fn)(int64_t *, int64_t);
  int64_t *cell;
  int64_t n;
};

static void *race_entry(void *p) {
  struct race *r = p;
  r->fn(r->cell, r->n);
  return 0;
}

/* The cell's last value, or -1 when a thread could not be started. */
int64_t c_race(void (*fn)(int64_t *, int64_t), int64_t start, int64_t n) {
  int64_t cell = start;
  struct race r = {fn, &cell, n};
  pthread_t threads[4];
  for (int i = 0; i < 4; i++)
    if (pthread_create(&threads[i], 0, race_entry, &r) != 0)
      return -1;
  for (int i = 0; i < 4; i++)
    pthread_join(threads[i], 0);
  return cell;
}

/* A lost exchange by construction. The cell sits in a page that is read-only, so the read of a min or max loop
 * succeeds and its lock cmpxchg, which writes even when it fails, faults. The handler makes the page writable and
 * stores a different value in the cell: when the cmpxchg runs again it finds that value and loses. No second
 * thread and no timing: exactly one exchange is lost, once, in every run. */
static int64_t *lost_cell;
static int64_t lost_next;
static int64_t lost_faults;

static void lost_handler(int sig, siginfo_t *info, void *context) {
  (void)sig;
  (void)info;
  (void)context;
  mprotect(lost_cell, 4096, PROT_READ | PROT_WRITE);
  *lost_cell = lost_next;
  lost_faults++;
}

/* Runs fn(cell, operand) on a cell holding start, whose first exchange finds next instead. out gets what fn
 * returned, the cell's final value and the number of exchanges that faulted: 1 when one was lost, 0 when none
 * was and -1 when the page could not be set up. */
void c_lost(int64_t (*fn)(int64_t *, int64_t), int64_t start, int64_t next, int64_t operand, int64_t *out) {
  out[0] = out[1] = 0;
  out[2] = -1;
  void *page = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (page == MAP_FAILED)
    return;
  struct sigaction act = {0}, old;
  act.sa_sigaction = lost_handler;
  act.sa_flags = SA_SIGINFO;
  sigemptyset(&act.sa_mask);
  if (sigaction(SIGSEGV, &act, &old) != 0) {
    munmap(page, 4096);
    return;
  }
  lost_cell = page;
  lost_next = next;
  lost_faults = 0;
  *lost_cell = start;
  if (mprotect(page, 4096, PROT_READ) == 0) {
    out[0] = fn(lost_cell, operand);
    out[2] = lost_faults;
  }
  mprotect(page, 4096, PROT_READ | PROT_WRITE);
  out[1] = *lost_cell;
  sigaction(SIGSEGV, &old, 0);
  munmap(page, 4096);
}
