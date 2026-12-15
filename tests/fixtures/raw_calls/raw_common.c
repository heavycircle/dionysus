// clang-format off: clang -verify reads each call's expectation from that call's own line.
// Headers that exist on Linux and Windows (winpthreads, MinGW's unistd.h).
#include <pthread.h>
#include <sched.h>
#include <stddef.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#include <vendor_lib.h>

static void *thread_main(void *arg)
{
    return arg;
}

static void init_once(void) {}

void raw_common(void);
void raw_common(void)
{
    pthread_t       t;
    pthread_mutex_t m;
    pthread_cond_t  c;
    pthread_once_t  once = PTHREAD_ONCE_INIT;

    // Darwin declares it by its own level, which _POSIX_C_SOURCE lowers.
#if (defined(_WIN32) || defined(_GNU_SOURCE) || defined(_DEFAULT_SOURCE) || defined(_BSD_SOURCE) || defined(__APPLE__)) \
    && (!defined(__APPLE__) || __DARWIN_C_LEVEL >= __DARWIN_C_FULL)
#define USLEEP_WARNS
    usleep(1); // expected-warning {{usleep() rounds down to whole milliseconds}} fix-it {{dino_sleep_us}}
#endif
    // glibc declares it only with POSIX feature macros (raw_strict leaves them out).
#if (!defined(__GLIBC__) || defined(__USE_XOPEN2K)) && !defined(__APPLE__)
    pthread_condattr_t attr;
    pthread_condattr_setclock(&attr, 1); // expected-warning {{dino_cond_timedwait() from <dino/core/thread.h>}}

    // The per-call escape hatch: no warning, and none expected.
    DINO_PLATFORM_CALL(pthread_condattr_setclock(&attr, 1));
    if (DINO_PLATFORM_CALL(pthread_condattr_setclock(&attr, 1)) != 0)
        return;

    // Flagged calls inside a system header's inline functions stay quiet.
    (void)vendor_set_clock(&attr);
    // A system header's macro expands in the project's code, where clang
    // reports it: documented, with DINO_PLATFORM_CALL as the way out.
    (void)VENDOR_CLOCK_MACRO(&attr); // expected-warning {{dino_cond_timedwait() from <dino/core/thread.h>}}
    (void)DINO_PLATFORM_CALL(VENDOR_CLOCK_MACRO(&attr));
#elif !defined(_GNU_SOURCE) && !defined(_DEFAULT_SOURCE) && !defined(USLEEP_WARNS)
    // expected-no-diagnostics
#endif

    // Calls that behave the same on every target stay quiet.
    sleep(1);
    pthread_create(&t, NULL, thread_main, NULL);
    pthread_join(t, NULL);
    pthread_detach(t);
    pthread_mutex_init(&m, NULL);
    pthread_mutex_lock(&m);
    pthread_mutex_trylock(&m);
    pthread_mutex_unlock(&m);
    pthread_cond_init(&c, NULL);
    pthread_cond_wait(&c, &m);
    struct timespec deadline = { 0, 0 };
    pthread_cond_timedwait(&c, &m, &deadline);
    pthread_cond_signal(&c);
    pthread_cond_broadcast(&c);
    pthread_cond_destroy(&c);
    pthread_mutex_destroy(&m);
    pthread_once(&once, init_once);
    sched_yield();
    struct timeval tv;
    gettimeofday(&tv, NULL);

    // Calls without a dino replacement stay quiet.
    (void)pthread_self();
}
