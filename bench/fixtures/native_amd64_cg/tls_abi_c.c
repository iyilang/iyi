/* The cc-compiled half of the thread-local fixture (bench/native_amd64_codegen_exercise.sh). tls_abi.ir, compiled
 * by the native backend, reads and writes c_counter, which is defined here, and this file reads n_counter, which
 * is defined there. Three threads each call into the native code: each must find the initial values and an
 * address of its own. tls_abi_twin.c is tls_abi.ir written in C. */
#include <pthread.h>
#include <stdint.h>

__thread int64_t c_counter = 5;
extern __thread int64_t n_counter;
int64_t n_bump(int64_t k);
void *n_addr(void);

int64_t c_peek(void) { return n_counter * 7 + c_counter; }

struct job {
  int64_t k;
  int64_t result;
  void *addr;
};

static void *job_entry(void *p) {
  struct job *j = p;
  int64_t first = n_bump(j->k);
  int64_t second = n_bump(j->k);
  j->result = (first * 31 + second) * 31 + c_peek();
  j->addr = n_addr();
  return 0;
}

/* The three results folded together, doubled, plus one when the four counters lie at four addresses. -1 when a
 * thread could not be started. */
int64_t c_tls_drive(void) {
  struct job jobs[3];
  pthread_t threads[3];
  int64_t acc = 0;
  for (int i = 0; i < 3; i++) {
    jobs[i].k = 10 * (i + 1);
    if (pthread_create(&threads[i], 0, job_entry, &jobs[i]) != 0)
      return -1;
    /* One at a time, so that every thread's block is alive when the addresses are compared. */
  }
  for (int i = 0; i < 3; i++) {
    pthread_join(threads[i], 0);
    acc = acc * 3 + jobs[i].result;
  }
  return acc * 2 + (n_bump(0) != 0);
}
