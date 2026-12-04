#pragma GCC system_header
// clang-format off: one redeclaration per call, laid out to be read.
#include_next <time.h>

#include "dino_portability.h"

// MinGW has no timegm; the SDK defines it (sdk/src/libc/timegm_win32.c).
#if defined(_WIN32) && defined(_TIME_H_) && !defined(DINO_NO_LIBC_SHIMS) && !defined(DINO__TIME_SHIMS)
#define DINO__TIME_SHIMS
time_t timegm(struct tm *tm);
#endif
