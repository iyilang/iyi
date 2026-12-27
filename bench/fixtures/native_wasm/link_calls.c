/* A program with C of its own (link_lib.c), which calls libc and is called back, and has a constructor. */
int c_entry(const char *);
int twice_of(int (*f)(int), int x) { return 2 * f(x); }
int main(int argc, char **argv) { return c_entry("from c"); }
