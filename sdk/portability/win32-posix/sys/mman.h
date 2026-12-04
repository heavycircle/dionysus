#pragma GCC system_header
// mmap() on Windows, where MinGW has no <sys/mman.h>. The SDK defines mmap,
// munmap and msync (sdk/src/libc/mmap_win32.c) over file mappings.
#ifndef DINO_WIN32_SYS_MMAN_H
#define DINO_WIN32_SYS_MMAN_H

#include <sys/types.h>

// Linux's values.
#define PROT_NONE  0
#define PROT_READ  1
#define PROT_WRITE 2
#define PROT_EXEC  4

#define MAP_SHARED    0x01
#define MAP_PRIVATE   0x02
#define MAP_FIXED     0x10
#define MAP_ANONYMOUS 0x20
#define MAP_ANON      MAP_ANONYMOUS
#define MAP_FAILED    ((void *)-1)

#define MS_ASYNC      1
#define MS_INVALIDATE 2
#define MS_SYNC       4

#ifndef DINO_NO_LIBC_SHIMS
#ifdef __cplusplus
extern "C"
{
#endif
void *mmap(void *addr, size_t length, int prot, int flags, int fd, off_t offset);
int   munmap(void *addr, size_t length);
int   msync(void *addr, size_t length, int flags);
#ifdef __cplusplus
}
#endif
#endif

#endif
