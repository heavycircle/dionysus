#include <time.h>

// MinGW has no timegm. _mkgmtime is the same call, normalizing tm, with a
// 64-bit time_t.
time_t timegm(struct tm *tm)
{
    return _mkgmtime(tm);
}
