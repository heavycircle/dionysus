#include <io.h>
#include <unistd.h>

#include "libc_win32_internal.h"

// MinGW has no fsync. Not _commit: it reports every failure as EBADF, and on a
// pipe FlushFileBuffers waits until the other end has read everything, where
// Linux fails at once with EINVAL.
int fsync(int fd)
{
    HANDLE h = (HANDLE)_get_osfhandle(fd);
    if (h == INVALID_HANDLE_VALUE)
    {
        errno = EBADF;
        return -1;
    }
    if (GetFileType(h) != FILE_TYPE_DISK)
    {
        errno = EINVAL;
        return -1;
    }
    if (FlushFileBuffers(h))
        return 0;
    // Windows flushes only through a handle that can write; Linux flushes
    // through any. EBADF is what write() on such a descriptor would say.
    errno = GetLastError() == ERROR_ACCESS_DENIED ? EBADF : dino__libc_errno();
    return -1;
}
