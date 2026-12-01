/* The cc-compiled half of the atomics fixture (bench/native_amd64_codegen_exercise.sh): four threads run one
 * function of atomic.ir on one cell at once. atomic_twin.c is atomic.ir written in C: linked with this file it
 * prints what the native program must print. */
#include <pthread.h>
#include <stdint.h>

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
