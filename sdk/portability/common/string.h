#pragma GCC system_header
// clang-format off: one redeclaration per call, laid out to be read.
#include_next <string.h>

#include "dino_portability.h"

// MinGW has no memmem or strsep; the SDK defines them (sdk/src/libc).
#if defined(_WIN32) && defined(_INC_STRING) && !defined(DINO_NO_LIBC_SHIMS) && !defined(DINO__STRING_SHIMS)
#define DINO__STRING_SHIMS
#ifdef __cplusplus
extern "C" {
#endif
void *memmem(const void *haystack, size_t haystack_len, const void *needle, size_t needle_len);
char *strsep(char **stringp, const char *delim);
#ifdef __cplusplus
}
#endif
#endif
