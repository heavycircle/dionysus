#pragma GCC system_header
// clang-format off: one redeclaration per call, laid out to be read.
#include_next <stdio.h>

#include "dino_portability.h"

// MinGW has no getline or getdelim; the SDK defines them
// (sdk/src/libc/getline_win32.c).
#if defined(_WIN32) && defined(_INC_STDIO) && !defined(DINO_NO_LIBC_SHIMS) && !defined(DINO__STDIO_SHIMS)
#define DINO__STDIO_SHIMS
#include <sys/types.h>
#ifdef __cplusplus
extern "C" {
#endif
ssize_t getdelim(char **lineptr, size_t *n, int delim, FILE *stream);
ssize_t getline(char **lineptr, size_t *n, FILE *stream);
#ifdef __cplusplus
}
#endif
#endif
