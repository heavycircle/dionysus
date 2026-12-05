#include <errno.h>
#include <time.h>

#include <dino/core/thread.h>

#include "cond_posix_internal.h"
#include "error_internal.h"

int dino_cond_init(pthread_cond_t *cond)
{
    if (!cond)
        return dino__fail(DINO_EINVAL);
    int rc = dino__cond_init_monotonic(cond);
    if (rc != 0)
    {
        errno = rc;
        return dino__fail_os();
    }
    return 0;
}

int dino_cond_timedwait(pthread_cond_t *cond, pthread_mutex_t *mutex, int timeout_ms)
{
    if (!cond || !mutex || timeout_ms < -1)
        return dino__fail(DINO_EINVAL);
    int rc = dino__cond_wait_ms(cond, mutex, timeout_ms);
    if (rc == ETIMEDOUT)
        return DINO_TIMEOUT;
    if (rc != 0)
    {
        errno = rc;
        return dino__fail_os();
    }
    return 0;
}
