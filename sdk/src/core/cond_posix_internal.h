#ifndef DINO_CORE_COND_POSIX_INTERNAL_H
#define DINO_CORE_COND_POSIX_INTERNAL_H

// Condition variables that time out by the monotonic clock, for
// cond_posix.c and mutex_posix.c. Linux sets the clock on the condition;
// macOS has no pthread_condattr_setclock, but waits for a relative time,
// which no change of the wall clock moves either.
#include <pthread.h>
#include <time.h>

static inline int dino__cond_init_monotonic(pthread_cond_t *cond)
{
#ifdef __APPLE__
    return pthread_cond_init(cond, NULL);
#else
    pthread_condattr_t attr;
    int                rc = pthread_condattr_init(&attr);
    if (rc == 0)
    {
        rc = pthread_condattr_setclock(&attr, CLOCK_MONOTONIC);
        if (rc == 0)
            rc = pthread_cond_init(cond, &attr);
        pthread_condattr_destroy(&attr);
    }
    return rc;
#endif
}

// pthread_cond_timedwait for timeout_ms from now (pthread_cond_wait for -1),
// on a condition made by dino__cond_init_monotonic.
static inline int dino__cond_wait_ms(pthread_cond_t *cond, pthread_mutex_t *mutex, int timeout_ms)
{
    if (timeout_ms < 0)
        return pthread_cond_wait(cond, mutex);
#ifdef __APPLE__
    struct timespec rel = { timeout_ms / 1000, (long)(timeout_ms % 1000) * 1000000L };
    return pthread_cond_timedwait_relative_np(cond, mutex, &rel);
#else
    struct timespec deadline;
    clock_gettime(CLOCK_MONOTONIC, &deadline);
    deadline.tv_sec += timeout_ms / 1000;
    deadline.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
    if (deadline.tv_nsec >= 1000000000L)
    {
        deadline.tv_sec++;
        deadline.tv_nsec -= 1000000000L;
    }
    return pthread_cond_timedwait(cond, mutex, &deadline);
#endif
}

#endif // DINO_CORE_COND_POSIX_INTERNAL_H
