#include <string.h>
/* What wide_move.ir says, in C. */
void copy_16(char *d, const char *s) { memcpy(d, s, 16); }
void copy_17(char *d, const char *s) { memcpy(d, s, 17); }
void copy_48(char *d, const char *s) { memcpy(d, s, 48); }
void copy_64(char *d, const char *s) { memcpy(d, s, 64); }
void copy_65(char *d, const char *s) { memcpy(d, s, 65); }
void copy_71(char *d, const char *s) { memcpy(d, s, 71); }
void copy_72(char *d, const char *s) { memcpy(d, s, 72); }
void copy_79(char *d, const char *s) { memcpy(d, s, 79); }
void copy_80(char *d, const char *s) { memcpy(d, s, 80); }
void copy_96(char *d, const char *s) { memcpy(d, s, 96); }
void copy_127(char *d, const char *s) { memcpy(d, s, 127); }
void copy_128(char *d, const char *s) { memcpy(d, s, 128); }
void copy_200(char *d, const char *s) { memcpy(d, s, 200); }
void copy_255(char *d, const char *s) { memcpy(d, s, 255); }
void copy_256(char *d, const char *s) { memcpy(d, s, 256); }
void zero_16(char *d, const char *s) { memset(d, 0, 16); }
void zero_31(char *d, const char *s) { memset(d, 0, 31); }
void zero_32(char *d, const char *s) { memset(d, 0, 32); }
void zero_33(char *d, const char *s) { memset(d, 0, 33); }
void zero_40(char *d, const char *s) { memset(d, 0, 40); }
void zero_47(char *d, const char *s) { memset(d, 0, 47); }
void zero_48(char *d, const char *s) { memset(d, 0, 48); }
void zero_100(char *d, const char *s) { memset(d, 0, 100); }
void zero_127(char *d, const char *s) { memset(d, 0, 127); }
void zero_128(char *d, const char *s) { memset(d, 0, 128); }
void move_up(char *d, const char *s) { memmove(d + 8, d, 96); }
void move_down(char *d, const char *s) { memmove(d, d + 8, 96); }
