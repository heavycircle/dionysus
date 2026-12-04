#include <unistd.h>

#include "libc_win32_internal.h"

// MinGW has no sysconf; this answers the CPU counts and the page size. Every
// processor group counts: GetSystemInfo sees only this process's group, at
// most 64 CPUs.
long sysconf(int name)
{
    SYSTEM_INFO si;
    switch (name)
    {
    case _SC_PAGESIZE:
        GetSystemInfo(&si);
        return (long)si.dwPageSize;
    case _SC_NPROCESSORS_CONF:
        return (long)GetMaximumProcessorCount(ALL_PROCESSOR_GROUPS);
    case _SC_NPROCESSORS_ONLN:
        return (long)GetActiveProcessorCount(ALL_PROCESSOR_GROUPS);
    default:
        errno = EINVAL;
        return -1;
    }
}
