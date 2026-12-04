#include <io.h>
#include <sys/file.h>

#include "libc_win32_internal.h"

// MinGW has no flock. LockFileEx locks are mandatory: nobody else may read or
// write the bytes they cover. Locking one byte far past any real end of file
// leaves the data alone, so the lock only stops other locks, as on Linux (the
// trick SQLite uses). Like flock, a lock belongs to the open file, not the
// process: two opens of one file conflict even within a process.
#define FAR_OFFSET_HIGH 0x7fffffff

int flock(int fd, int operation)
{
    HANDLE h = (HANDLE)_get_osfhandle(fd);
    if (h == INVALID_HANDLE_VALUE)
    {
        errno = EBADF;
        return -1;
    }
    int        kind = operation & ~LOCK_NB;
    OVERLAPPED ov   = { 0 };
    ov.OffsetHigh   = FAR_OFFSET_HIGH;
    if (kind != LOCK_SH && kind != LOCK_EX && kind != LOCK_UN)
    {
        errno = EINVAL;
        return -1;
    }
    // Windows locks stack, so drop the one held before taking another. Linux
    // doesn't promise an atomic change from shared to exclusive either. Its
    // failure means nothing was held (wine 10 says ERROR_LOCK_VIOLATION there,
    // not ERROR_NOT_LOCKED), and LOCK_UN of an unlocked file succeeds on Linux.
    UnlockFileEx(h, 0, 1, 0, &ov);
    if (kind == LOCK_UN)
        return 0;
    DWORD flags = (kind == LOCK_EX ? LOCKFILE_EXCLUSIVE_LOCK : 0)
        | (operation & LOCK_NB ? LOCKFILE_FAIL_IMMEDIATELY : 0);
    if (LockFileEx(h, flags, 0, 1, 0, &ov))
        return 0;
    errno = GetLastError() == ERROR_LOCK_VIOLATION ? EWOULDBLOCK : dino__libc_errno();
    return -1;
}
