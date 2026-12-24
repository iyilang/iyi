#include <stdint.h>
#include <stdio.h>

#ifdef REFERENCE
uint64_t test_bit(uint64_t value) { return (value >> 17) & 1; }
uint64_t test_shifted(uint64_t value) { return (value >> 17) & 1; }
uint64_t test_flag(uint64_t value) { return value != 7; }
uint32_t test_store(uint32_t *target, int32_t value) {
  *target = (uint32_t)value;
  return *target;
}
#else
uint64_t test_bit(uint64_t);
uint64_t test_shifted(uint64_t);
uint64_t test_flag(uint64_t);
uint32_t test_store(uint32_t *, int32_t);
#endif

int main(void) {
  uint32_t out = 0;
  printf("%llu %llu %llu %llu %llu %llu %u\n",
         (unsigned long long)test_bit(131072), (unsigned long long)test_bit(1),
         (unsigned long long)test_shifted(131072),
         (unsigned long long)test_shifted(1), (unsigned long long)test_flag(7),
         (unsigned long long)test_flag(8), test_store(&out, -123456));
  return 0;
}
