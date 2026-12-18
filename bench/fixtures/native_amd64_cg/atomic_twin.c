/* atomic.ir written in C (bench/native_amd64_codegen_exercise.sh): linked with atomic_c.c, this prints what the
 * native program must print. Edit the three files together. */
#include <stdint.h>
#include <stdio.h>

int64_t c_race(void (*fn)(int64_t *, int64_t), int64_t start, int64_t n);
void c_lost(int64_t (*fn)(int64_t *, int64_t), int64_t start, int64_t next, int64_t operand, int64_t *out);

static int8_t g8 = -128;
static int16_t g16 = 1000;
static int32_t g32 = -5;
static int64_t g64 = 10;
static void *slot;

static int64_t n_ops(void) {
  int64_t h = 0;
  h = h * 31 + (int64_t)__atomic_exchange_n(&g8, (int8_t)-1, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g8, (int8_t)-74, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g8, (int8_t)1, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g8, (int8_t)33, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g8, (int8_t)1, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g8, (int8_t)-31, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g8, (int8_t)3, __ATOMIC_RELAXED);
  { int8_t v = (int8_t)85; int8_t old = g8; g8 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)3; int8_t old = g8; g8 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)61; int8_t old = g8; g8 = ((uint8_t)old > (uint8_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)85; int8_t old = g8; g8 = ((uint8_t)old < (uint8_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t exp = (int8_t)61; int ok = __atomic_compare_exchange_n(&g8, &exp, (int8_t)-74, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int8_t exp = (int8_t)-73; int ok = __atomic_compare_exchange_n(&g8, &exp, (int8_t)72, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g8, (int8_t)102, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g8, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g16, (int16_t)127, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g16, (int16_t)1, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g16, (int16_t)-1, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g16, (int16_t)127, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g16, (int16_t)25566, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g16, (int16_t)-128, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g16, (int16_t)127, __ATOMIC_RELEASE);
  { int16_t v = (int16_t)3; int16_t old = g16; g16 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)85; int16_t old = g16; g16 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)85; int16_t old = g16; g16 = ((uint16_t)old > (uint16_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)-6230; int16_t old = g16; g16 = ((uint16_t)old < (uint16_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t exp = (int16_t)85; int ok = __atomic_compare_exchange_n(&g16, &exp, (int16_t)-13274, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int16_t exp = (int16_t)-13273; int ok = __atomic_compare_exchange_n(&g16, &exp, (int16_t)-5018, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g16, (int16_t)341, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g16, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g32, (int32_t)1588852833, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g32, (int32_t)-429802691, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g32, (int32_t)253055418, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g32, (int32_t)268012151, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g32, (int32_t)1, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g32, (int32_t)-128, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g32, (int32_t)552427673, __ATOMIC_ACQUIRE);
  { int32_t v = (int32_t)1; int32_t old = g32; g32 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)3; int32_t old = g32; g32 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)-1; int32_t old = g32; g32 = ((uint32_t)old > (uint32_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)127; int32_t old = g32; g32 = ((uint32_t)old < (uint32_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t exp = (int32_t)127; int ok = __atomic_compare_exchange_n(&g32, &exp, (int32_t)-1208158650, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int32_t exp = (int32_t)-1208158649; int ok = __atomic_compare_exchange_n(&g32, &exp, (int32_t)-1217788533, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g32, (int32_t)357565629, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g32, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g64, (int64_t)14847056646439733364ULL, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g64, (int64_t)9958986177950728460ULL, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g64, (int64_t)18446744073709551615ULL, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g64, (int64_t)17124180492693862559ULL, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g64, (int64_t)18446744073709551615ULL, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g64, (int64_t)18446744073709551615ULL, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g64, (int64_t)7483026328384047717ULL, __ATOMIC_SEQ_CST);
  { int64_t v = (int64_t)3ULL; int64_t old = g64; g64 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)2523769268467604253ULL; int64_t old = g64; g64 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)3ULL; int64_t old = g64; g64 = ((uint64_t)old > (uint64_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)85ULL; int64_t old = g64; g64 = ((uint64_t)old < (uint64_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t exp = (int64_t)3ULL; int ok = __atomic_compare_exchange_n(&g64, &exp, (int64_t)3772543373215674500ULL, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int64_t exp = (int64_t)3772543373215674501ULL; int ok = __atomic_compare_exchange_n(&g64, &exp, (int64_t)5024236901244157544ULL, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g64, (int64_t)1323168543415803499ULL, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g64, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g8, (int8_t)-48, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g8, (int8_t)-128, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g8, (int8_t)127, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g8, (int8_t)-128, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g8, (int8_t)85, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g8, (int8_t)3, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g8, (int8_t)-128, __ATOMIC_ACQ_REL);
  { int8_t v = (int8_t)-128; int8_t old = g8; g8 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)-1; int8_t old = g8; g8 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)85; int8_t old = g8; g8 = ((uint8_t)old > (uint8_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)3; int8_t old = g8; g8 = ((uint8_t)old < (uint8_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t exp = (int8_t)3; int ok = __atomic_compare_exchange_n(&g8, &exp, (int8_t)125, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int8_t exp = (int8_t)126; int ok = __atomic_compare_exchange_n(&g8, &exp, (int8_t)-63, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g8, (int8_t)-40, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g8, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g16, (int16_t)85, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g16, (int16_t)-1300, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g16, (int16_t)3, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g16, (int16_t)-1, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g16, (int16_t)-28184, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g16, (int16_t)127, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g16, (int16_t)-128, __ATOMIC_RELAXED);
  { int16_t v = (int16_t)-10899; int16_t old = g16; g16 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)127; int16_t old = g16; g16 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)127; int16_t old = g16; g16 = ((uint16_t)old > (uint16_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)85; int16_t old = g16; g16 = ((uint16_t)old < (uint16_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t exp = (int16_t)85; int ok = __atomic_compare_exchange_n(&g16, &exp, (int16_t)-24030, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int16_t exp = (int16_t)-24029; int ok = __atomic_compare_exchange_n(&g16, &exp, (int16_t)22341, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g16, (int16_t)14102, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g16, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g32, (int32_t)1833533499, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g32, (int32_t)1, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g32, (int32_t)-128, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g32, (int32_t)85, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g32, (int32_t)1, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g32, (int32_t)28967167, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g32, (int32_t)3, __ATOMIC_RELEASE);
  { int32_t v = (int32_t)85; int32_t old = g32; g32 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)1; int32_t old = g32; g32 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)-125194133; int32_t old = g32; g32 = ((uint32_t)old > (uint32_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)1; int32_t old = g32; g32 = ((uint32_t)old < (uint32_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t exp = (int32_t)1; int ok = __atomic_compare_exchange_n(&g32, &exp, (int32_t)1079103938, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int32_t exp = (int32_t)1079103939; int ok = __atomic_compare_exchange_n(&g32, &exp, (int32_t)-745863848, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g32, (int32_t)-717257886, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g32, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g64, (int64_t)127ULL, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g64, (int64_t)85ULL, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g64, (int64_t)18446744073709551488ULL, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g64, (int64_t)14148808008066998802ULL, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g64, (int64_t)85ULL, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g64, (int64_t)85ULL, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g64, (int64_t)1ULL, __ATOMIC_ACQUIRE);
  { int64_t v = (int64_t)14405597414764627735ULL; int64_t old = g64; g64 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)127ULL; int64_t old = g64; g64 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)18446744073709551615ULL; int64_t old = g64; g64 = ((uint64_t)old > (uint64_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)85ULL; int64_t old = g64; g64 = ((uint64_t)old < (uint64_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t exp = (int64_t)85ULL; int ok = __atomic_compare_exchange_n(&g64, &exp, (int64_t)12872393152386946454ULL, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int64_t exp = (int64_t)12872393152386946455ULL; int ok = __atomic_compare_exchange_n(&g64, &exp, (int64_t)1718052264594495111ULL, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g64, (int64_t)7911787613314993203ULL, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g64, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g8, (int8_t)-1, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g8, (int8_t)1, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g8, (int8_t)3, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g8, (int8_t)3, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g8, (int8_t)3, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g8, (int8_t)127, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g8, (int8_t)-128, __ATOMIC_SEQ_CST);
  { int8_t v = (int8_t)-128; int8_t old = g8; g8 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)-128; int8_t old = g8; g8 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)-30; int8_t old = g8; g8 = ((uint8_t)old > (uint8_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t v = (int8_t)-128; int8_t old = g8; g8 = ((uint8_t)old < (uint8_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int8_t exp = (int8_t)-128; int ok = __atomic_compare_exchange_n(&g8, &exp, (int8_t)-38, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int8_t exp = (int8_t)-37; int ok = __atomic_compare_exchange_n(&g8, &exp, (int8_t)-29, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g8, (int8_t)16, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g8, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g16, (int16_t)-1, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g16, (int16_t)1, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g16, (int16_t)-1, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g16, (int16_t)-1, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g16, (int16_t)127, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g16, (int16_t)3, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g16, (int16_t)3, __ATOMIC_ACQ_REL);
  { int16_t v = (int16_t)-1; int16_t old = g16; g16 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)-1; int16_t old = g16; g16 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)127; int16_t old = g16; g16 = ((uint16_t)old > (uint16_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t v = (int16_t)1; int16_t old = g16; g16 = ((uint16_t)old < (uint16_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int16_t exp = (int16_t)1; int ok = __atomic_compare_exchange_n(&g16, &exp, (int16_t)-10012, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int16_t exp = (int16_t)-10011; int ok = __atomic_compare_exchange_n(&g16, &exp, (int16_t)-16919, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g16, (int16_t)-20799, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g16, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g32, (int32_t)1623581469, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g32, (int32_t)127, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g32, (int32_t)3, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g32, (int32_t)-128, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g32, (int32_t)-128, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g32, (int32_t)127, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g32, (int32_t)-805136772, __ATOMIC_RELAXED);
  { int32_t v = (int32_t)-508528645; int32_t old = g32; g32 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)3; int32_t old = g32; g32 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)-33948757; int32_t old = g32; g32 = ((uint32_t)old > (uint32_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t v = (int32_t)3; int32_t old = g32; g32 = ((uint32_t)old < (uint32_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int32_t exp = (int32_t)3; int ok = __atomic_compare_exchange_n(&g32, &exp, (int32_t)-573078799, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int32_t exp = (int32_t)-573078798; int ok = __atomic_compare_exchange_n(&g32, &exp, (int32_t)-886159781, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g32, (int32_t)1043051869, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g32, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_exchange_n(&g64, (int64_t)9105506966694236861ULL, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_add(&g64, (int64_t)3ULL, __ATOMIC_RELEASE);
  h = h * 31 + (int64_t)__atomic_fetch_sub(&g64, (int64_t)4623112579190702228ULL, __ATOMIC_ACQUIRE);
  h = h * 31 + (int64_t)__atomic_fetch_and(&g64, (int64_t)7839581997248244542ULL, __ATOMIC_SEQ_CST);
  h = h * 31 + (int64_t)__atomic_fetch_or(&g64, (int64_t)4407775355255041868ULL, __ATOMIC_ACQ_REL);
  h = h * 31 + (int64_t)__atomic_fetch_xor(&g64, (int64_t)6290182896855599616ULL, __ATOMIC_RELAXED);
  h = h * 31 + (int64_t)__atomic_fetch_nand(&g64, (int64_t)7611091337689730931ULL, __ATOMIC_RELEASE);
  { int64_t v = (int64_t)1ULL; int64_t old = g64; g64 = (old > v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)1ULL; int64_t old = g64; g64 = (old < v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)85ULL; int64_t old = g64; g64 = ((uint64_t)old > (uint64_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t v = (int64_t)16914807633185578752ULL; int64_t old = g64; g64 = ((uint64_t)old < (uint64_t)v) ? old : v; h = h * 31 + (int64_t)old; }
  { int64_t exp = (int64_t)85ULL; int ok = __atomic_compare_exchange_n(&g64, &exp, (int64_t)18375128843336880133ULL, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  { int64_t exp = (int64_t)18375128843336880134ULL; int ok = __atomic_compare_exchange_n(&g64, &exp, (int64_t)9582735863361276271ULL, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED); h = (h * 31 + (int64_t)exp) * 31 + ok; }
  __atomic_store_n(&g64, (int64_t)16770450570346533317ULL, __ATOMIC_SEQ_CST); __atomic_thread_fence(__ATOMIC_SEQ_CST); h = h * 31 + (int64_t)__atomic_load_n(&g64, __ATOMIC_SEQ_CST);
  return h;
}

static int64_t n_ptr(void) {
  void *first = __atomic_exchange_n(&slot, (void *)&g8, __ATOMIC_SEQ_CST);
  void *exp = &g8;
  int won = __atomic_compare_exchange_n(&slot, &exp, (void *)&g16, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
  void *exp2 = &g8;
  int lost = __atomic_compare_exchange_n(&slot, &exp2, (void *)&g32, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
  return (int64_t)(first == 0) | (int64_t)won << 1 | (int64_t)(exp2 == (void *)&g16) << 2 | (int64_t)lost << 3;
}

static void n_race_add(int64_t *cell, int64_t n) {
  for (int64_t i = 0; i < n; i++)
    __atomic_fetch_add(cell, 1, __ATOMIC_SEQ_CST);
}
static void n_race_sub(int64_t *cell, int64_t n) {
  for (int64_t i = 0; i < n; i++)
    __atomic_fetch_sub(cell, 3, __ATOMIC_RELAXED);
}
static void n_race_cas(int64_t *cell, int64_t n) {
  for (int64_t i = 0; i < n; i++) {
    int64_t seen = __atomic_load_n(cell, __ATOMIC_ACQUIRE);
    while (!__atomic_compare_exchange_n(cell, &seen, seen + 5, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
    }
  }
}
static void n_race_loop(int64_t *cell, int64_t n) {
  for (int64_t i = 0; i < n; i++) {
    __atomic_fetch_xor(cell, 4294967295LL, __ATOMIC_SEQ_CST);
    __atomic_fetch_or(cell, 1099511627776LL, __ATOMIC_RELEASE);
  }
}

/* The min and max races: every exchange takes the value it found out of the tally and puts the one it stored in. */
static int64_t tally[65536];
#define RACE_MINMAX(NAME, T, A, B, C, D)                                                                         \
  static void NAME(int64_t *cell, int64_t n) {                                                                   \
    T *p = (T *)cell;                                                                                            \
    for (int64_t i = 0; i < n; i++) {                                                                            \
      T v = (T)(i * A + B);                                                                                      \
      T old = __atomic_load_n(p, __ATOMIC_SEQ_CST);                                                              \
      while (!__atomic_compare_exchange_n(p, &old, old > v ? old : v, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) { \
      }                                                                                                          \
      __atomic_fetch_sub(&tally[(int64_t)old + 32768], 1, __ATOMIC_SEQ_CST);                                     \
      __atomic_fetch_add(&tally[(int64_t)(old > v ? old : v) + 32768], 1, __ATOMIC_SEQ_CST);                     \
      T w = (T)(i * C + D);                                                                                      \
      old = __atomic_load_n(p, __ATOMIC_SEQ_CST);                                                                \
      while (!__atomic_compare_exchange_n(p, &old, old < w ? old : w, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) { \
      }                                                                                                          \
      __atomic_fetch_sub(&tally[(int64_t)old + 32768], 1, __ATOMIC_SEQ_CST);                                     \
      __atomic_fetch_add(&tally[(int64_t)(old < w ? old : w) + 32768], 1, __ATOMIC_SEQ_CST);                     \
    }                                                                                                            \
  }
RACE_MINMAX(n_race_minmax8, int8_t, 37, 11, 91, 5)
RACE_MINMAX(n_race_minmax16, int16_t, 40503, 977, 25173, 13849)
static int64_t n_tally_left(int64_t first, int64_t last) {
  int64_t left = 0;
  tally[first + 32768] += 1;
  tally[last + 32768] -= 1;
  for (int k = 0; k < 65536; k++) {
    left += tally[k] != 0;
    tally[k] = 0;
  }
  return left;
}

/* The lost exchanges: a min or a max whose first exchange c_lost makes lose. */
#define LOST_MINMAX(NAME, T, CMP)                                                                              \
  static int64_t NAME(int64_t *cell, int64_t v) {                                                              \
    T *p = (T *)cell;                                                                                          \
    T w = (T)v;                                                                                                \
    T old = __atomic_load_n(p, __ATOMIC_SEQ_CST);                                                              \
    while (!__atomic_compare_exchange_n(p, &old, old CMP w ? old : w, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) { \
    }                                                                                                          \
    return (int64_t)old;                                                                                       \
  }
LOST_MINMAX(n_lost_max8, int8_t, >)
LOST_MINMAX(n_lost_min8, int8_t, <)
LOST_MINMAX(n_lost_max16, int16_t, >)
LOST_MINMAX(n_lost_min16, int16_t, <)
static void n_lost(int64_t (*fn)(int64_t *, int64_t), int64_t start, int64_t next, int64_t v) {
  int64_t out[3];
  c_lost(fn, start, next, v, out);
  printf("%ld\n%ld\n%ld\n", out[0], out[1], out[2]);
}

/* A compare-and-exchange of a flag, won and then lost. */
static _Bool flag = 1;
static int64_t n_flag(void) {
  _Bool exp = 1;
  int won = __atomic_compare_exchange_n(&flag, &exp, (_Bool)0, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
  int64_t found = exp;
  _Bool exp2 = 1;
  int won2 = __atomic_compare_exchange_n(&flag, &exp2, (_Bool)0, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
  return found | (int64_t)won << 1 | (int64_t)exp2 << 2 | (int64_t)won2 << 3;
}

int main(void) {
  printf("%ld\n", n_ops());
  printf("%ld\n", (int64_t)g8);
  printf("%ld\n", (int64_t)g16);
  printf("%ld\n", (int64_t)g32);
  printf("%ld\n", g64);
  printf("%ld\n", n_ptr());
  printf("%ld\n", c_race(n_race_add, 7, 200000));
  printf("%ld\n", c_race(n_race_sub, 7, 200000));
  printf("%ld\n", c_race(n_race_cas, 7, 100000));
  printf("%ld\n", c_race(n_race_loop, 7, 50001));
  printf("%ld\n", n_tally_left(7, (int8_t)c_race(n_race_minmax8, 7, 200000)));
  printf("%ld\n", n_tally_left(7, (int16_t)c_race(n_race_minmax16, 7, 200000)));
  n_lost(n_lost_max8, -1, 5, 3);
  n_lost(n_lost_min8, 5, -1, 3);
  n_lost(n_lost_max16, -1, 5, 3);
  n_lost(n_lost_min16, 5, -1, 3);
  printf("%ld\n", n_flag());
  return 0;
}
