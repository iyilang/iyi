/* win64_teb.ir written in C: the reference of the Windows thread-environment-block fixture. It prints the lines the
 * native build of win64_teb.ir must print: each of the eight facts it reads from the block holds. Keep the two in
 * step. */
int printf(const char *, ...);

int main(void) {
  int line;
  for (line = 0; line < 8; line++) printf("%lld\n", 1LL);
  return 0;
}
