#pragma GCC system_header
// flock() on Windows, where MinGW's <sys/file.h> has none. The SDK defines it
// (sdk/src/libc/flock_win32.c), advisory as on Linux.
#include_next <sys/file.h>

#ifndef DINO_WIN32_SYS_FILE_H
#define DINO_WIN32_SYS_FILE_H

// Linux's values.
#define LOCK_SH 1
#define LOCK_EX 2
#define LOCK_NB 4
#define LOCK_UN 8

#ifndef DINO_NO_LIBC_SHIMS
#ifdef __cplusplus
extern "C"
{
#endif
int flock(int fd, int operation);
#ifdef __cplusplus
}
#endif
#endif

#endif
