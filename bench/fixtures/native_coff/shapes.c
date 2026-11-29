/* The shapes of a COFF object the hosted compiler's own objects do not have, for the native COFF gate
 * (bench/native_coff_exercise.sh), which compiles this with `clang -c --target=x86_64-pc-windows-msvc`, once as
 * it is and once with a section per function and per datum, and requires the native reader to report what
 * llvm-readobj reports and the native writer to write back what was read:
 *   - a weak definition, which COFF states as a weak external with a fallback symbol in an auxiliary record;
 *   - a weak reference nothing defines;
 *   - a section whose name is longer than the eight bytes a section header holds;
 *   - thread-local data, zero-filled data, a table of addresses, and a call the linker must find elsewhere;
 *   - with a section per function, COMDAT sections and their selections.
 * Nothing here is run: the file has no main. */

__declspec(thread) int shapes_thread_counter = 5;
int shapes_word = 7;
int shapes_zeroed[64];

extern int shapes_elsewhere(int);
extern int shapes_maybe(int) __attribute__((weak));

__attribute__((weak)) int shapes_default(int value) { return value + 1; }

__attribute__((section(".shapes_long_section_name"))) int shapes_in_long_section = 3;

static int shapes_twice(int value) { return value * 2; }
static int shapes_thrice(int value) { return value * 3; }

int (*const shapes_table[])(int) = {shapes_twice, shapes_thrice, shapes_default};

int shapes_sum(int count) {
  int total = shapes_word + shapes_thread_counter + shapes_in_long_section;
  for (int i = 0; i < count; i++) {
    total += shapes_table[i % 3](i) + shapes_zeroed[i % 64];
  }
  if (shapes_maybe) {
    total += shapes_maybe(total);
  }
  return shapes_elsewhere(total);
}

double shapes_half(double value) { return value * 0.5; }
