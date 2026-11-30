// The clang-compiled C++ half of the exception funclet fixture eh_core.ir (bench/native_win64_eh_exercise.sh):
// frames of the C++ exception model, with destructors, that native frames throw into and through, both ways. It
// defines the int exception's type descriptor and throw info for both halves (its own throw and catch of an int).
// No header of the host: it declares what it calls, and links with the stand-in runtime's printf.
extern "C" int printf(const char *, ...);
extern "C" void n_throw_int(int v);
extern "C" int n_pass(int v);
extern "C" int xmm_ret(int v);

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

// Throws a double: a type only a catch-all of the fixture takes.
extern "C" void cpp_throw_double(double d) { throw d; }

// Fills every callee-saved register with junk, then throws: the unwinder restores the caller's from this frame's
// unwind codes, so a value the caller kept anywhere else is lost.
extern "C" __attribute__((noinline)) void cpp_clobber_throw(int v) {
  __asm__ volatile(
      "movq $0x1111, %%rbx\n movq $0x2222, %%rsi\n movq $0x3333, %%rdi\n movq $0x4444, %%r12\n"
      "movq $0x5555, %%r13\n movq $0x6666, %%r14\n movq $0x7777, %%r15\n"
      "xorps %%xmm6, %%xmm6\n xorps %%xmm7, %%xmm7\n xorps %%xmm8, %%xmm8\n xorps %%xmm9, %%xmm9\n xorps %%xmm10, %%xmm10\n"
      "xorps %%xmm11, %%xmm11\n xorps %%xmm12, %%xmm12\n xorps %%xmm13, %%xmm13\n xorps %%xmm14, %%xmm14\n xorps %%xmm15, %%xmm15\n"
      : : : "rbx", "rsi", "rdi", "r12", "r13", "r14", "r15", "xmm6", "xmm7", "xmm8", "xmm9", "xmm10", "xmm11", "xmm12",
            "xmm13", "xmm14", "xmm15");
  throw v;
}

// Calls xmm_ret, whose catch funclet saves xmm6 and rbx and returns, with a double and an integer of its own held
// across the call: a funclet epilogue that frees the wrong amount returns nowhere.
extern "C" __attribute__((noinline)) int cpp_xmm_ret(int v) {
  double d = v * 0.5 + 0.25;
  int k = v * 11;
  int r = xmm_ret(v);
  printf("cpp: xmm_ret %d kept %d %d\n", r, (int)(d * 4), k);
  return r;
}
