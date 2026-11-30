/* wide_ops.ir written in C (bench/native_amd64_codegen_exercise.sh): linked with wide_ops_c.c, this prints what
 * the native program must print. Edit the three files together. */
#include <stdint.h>

typedef __int128 i128;
typedef unsigned __int128 u128;

i128 __iyi_native_fptosi_sat_i128(double x);
u128 __iyi_native_fptoui_sat_i128(double x);

i128 n_zext8(int64_t x) { return (i128)(uint8_t)x; }
i128 n_zext16(int64_t x) { return (i128)(uint16_t)x; }
i128 n_zext32(int64_t x) { return (i128)(uint32_t)x; }
i128 n_sext8(int64_t x) { return (i128)(int8_t)x; }
i128 n_sext32(int64_t x) { return (i128)(int32_t)x; }
int64_t n_trunc8(i128 w, int64_t y) {
  int8_t n = (int8_t)w, m = (int8_t)y;
  return ((int64_t)((uint64_t)(int64_t)n << 2)) ^ ((int64_t)(n < m) << 1) ^ (int64_t)(n == m);
}
int64_t n_trunc16(i128 w, int64_t y) {
  int16_t n = (int16_t)w, m = (int16_t)y;
  return ((int64_t)((uint64_t)(int64_t)n << 2)) ^ ((int64_t)(n < m) << 1) ^ (int64_t)(n == m);
}
int64_t n_trunc32(i128 w, int64_t y) {
  int32_t n = (int32_t)w, m = (int32_t)y;
  return ((int64_t)((uint64_t)(int64_t)n << 2)) ^ ((int64_t)(n < m) << 1) ^ (int64_t)(n == m);
}
i128 n_sdiv(i128 a, i128 b) { return a / b; }
i128 n_udiv(i128 a, i128 b) { return (i128)((u128)a / (u128)b); }
i128 n_srem(i128 a, i128 b) { return a % b; }
i128 n_urem(i128 a, i128 b) { return (i128)((u128)a % (u128)b); }
i128 n_fptosi(double x) { return __iyi_native_fptosi_sat_i128(x); }
i128 n_fptoui(double x) { return (i128)__iyi_native_fptoui_sat_i128(x); }
i128 n_fptosi32(float x) { return __iyi_native_fptosi_sat_i128((double)x); }
i128 n_fptoui32(float x) { return (i128)__iyi_native_fptoui_sat_i128((double)x); }
i128 n_smul(i128 a, i128 b) { return (i128)((u128)a * (u128)b); }
int64_t n_smul_overflows(i128 a, i128 b) {
  i128 r;
  return __builtin_mul_overflow(a, b, &r);
}
