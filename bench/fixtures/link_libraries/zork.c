/* The C library the programs of this directory link (bench/selfhost_link_libraries_exercise.sh builds it there):
   functions and data of a shared one, and a static one that needs the C runtime and a second static library. */
#if defined(_WIN32) && defined(ZORK_SHARED)
#define API __declspec(dllexport)
#else
#define API
#endif

#if defined(ZORK_SHARED)
API int zork_data = 40;
API int zork_answer(void) { return zork_data + 2; }
API int zork_call(int (*callback)(int), int n) { return callback(n) + 1; }
#elif defined(ZORK_NEEDS)
void *malloc(unsigned long long size);
void free(void *memory);
int zork_base(int n);
int zork_needs(int n) {
  int *held = malloc(sizeof(int));
  int answer;
  *held = zork_base(n);
  answer = *held;
  free(held);
  return answer;
}
#elif defined(ZORK_BASE)
int zork_base(int n) { return n * 3; }
#elif defined(ZORK_THREAD)
__thread int zork_own = 5;
int zork_own_read(void) { return zork_own; }
#endif
