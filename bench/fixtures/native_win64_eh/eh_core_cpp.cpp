// The clang-compiled C++ half of the exception funclet fixture eh_core.ir (bench/native_win64_eh_exercise.sh):
// frames of the C++ exception model, with destructors, that native frames throw into and through, both ways. It
// defines the int exception's type descriptor and throw info for both halves (its own throw and catch of an int).
// No header of the host: it declares what it calls, and links with the stand-in runtime's printf.
extern "C" int printf(const char *, ...);
extern "C" void n_throw_int(int v);
extern "C" int n_pass(int v);

struct Noisy {
  int id;
  ~Noisy() { printf("cpp: ~Noisy %d\n", id); }
};

// Throws an int from C++, through a destructor.
extern "C" void cpp_throw_int(int v) {
  Noisy n{v};
  throw v;
}

// Catches an int a native function throws.
extern "C" int cpp_catch_native(int v) {
  try {
    Noisy n{v};
    n_throw_int(v);
  } catch (int x) {
    printf("cpp: caught %d from native\n", x);
    return x;
  }
  return -1;
}

// A C++ frame with a destructor between native frames: n_pass throws, and the exception passes here.
extern "C" int cpp_between(int v) {
  Noisy n{100 + v};
  return n_pass(v);
}
