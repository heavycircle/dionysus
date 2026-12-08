#include <dino/util/logging.h>

#include <ctype.h>
#include <errno.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#endif

#define LINE_BYTES 1024
#define MS_PER_DAY 86400000ULL
#define UNRESOLVED (-1)

static atomic_int          current_level = UNRESOLVED;
static FILE               *output;
static dino_log_callback_t callback;
static void               *callback_userdata;

// Held while a line is written and while the output is switched, so once
// dino_log_set_output returns no thread still writes to the old stream, and
// the caller may close it. Served in ticket order, so threads that log without
// pause can't starve the others (an unfair mutex lets them), and waiters sleep,
// as a write can block for long (a paused pipe reader, a slow callback).
// Statically initialized, so nothing is allocated for every dino_test leak
// check to report.
static unsigned next_ticket, now_serving;
#ifdef _WIN32
static SRWLOCK            guard = SRWLOCK_INIT;
static CONDITION_VARIABLE turn  = CONDITION_VARIABLE_INIT;

static void take_lock(void)
{
    AcquireSRWLockExclusive(&guard);
    unsigned ticket = next_ticket++;
    while (now_serving != ticket)
        SleepConditionVariableSRW(&turn, &guard, INFINITE, 0);
    ReleaseSRWLockExclusive(&guard);
}

static void drop_lock(void)
{
    AcquireSRWLockExclusive(&guard);
    now_serving++;
    ReleaseSRWLockExclusive(&guard);
    WakeAllConditionVariable(&turn);
}
#else
static pthread_mutex_t guard = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t  turn  = PTHREAD_COND_INITIALIZER;

static void take_lock(void)
{
    pthread_mutex_lock(&guard);
    unsigned ticket = next_ticket++;
    while (now_serving != ticket)
        pthread_cond_wait(&turn, &guard);
    pthread_mutex_unlock(&guard);
}

static void drop_lock(void)
{
    pthread_mutex_lock(&guard);
    now_serving++;
    pthread_mutex_unlock(&guard);
    pthread_cond_broadcast(&turn);
}
#endif

static const char *const level_names[]   = { "trace", "debug", "info", "warn", "error", "off" };
static const char        level_letters[] = "TDIWE";

static int names_equal(const char *a, const char *b)
{
    for (; *a && *b; a++, b++)
        if (tolower((unsigned char)*a) != *b)
            return 0;
    return *a == *b;
}

static int default_level(void)
{
#ifdef NDEBUG
    int fallback = DINO_LOG_LEVEL_INFO;
#else
    int fallback = DINO_LOG_LEVEL_DEBUG;
#endif
    const char *env = getenv("DINO_LOG");
    if (!env)
        return fallback;
    for (int i = DINO_LOG_LEVEL_TRACE; i <= DINO_LOG_LEVEL_OFF; i++)
        if (names_equal(env, level_names[i]))
            return i;
    if (names_equal(env, "warning"))
        return DINO_LOG_LEVEL_WARN;
    // Said once, when the level is first needed, so a typo doesn't go unseen.
    fprintf(stderr,
        "dino: DINO_LOG=%s is not a log level (trace, debug, info, warn, error, off); using %s\n",
        env, level_names[fallback]);
    return fallback;
}

void dino_log_set_level(dino_log_level_t level)
{
    if (level >= DINO_LOG_LEVEL_TRACE && level <= DINO_LOG_LEVEL_OFF)
        atomic_store(&current_level, (int)level);
}

dino_log_level_t dino_log_get_level(void)
{
    int level = atomic_load(&current_level);
    if (level == UNRESOLVED)
    {
        // Losing the race means another thread resolved it or set it explicitly;
        // either way its value wins.
        int expected = UNRESOLVED;
        level        = default_level();
        if (!atomic_compare_exchange_strong(&current_level, &expected, level))
            level = expected;
    }
    return (dino_log_level_t)level;
}

void dino_log_set_output(FILE *stream)
{
    take_lock();
    output = stream;
    drop_lock();
}

void dino_log_set_callback(dino_log_callback_t fn, void *userdata)
{
    take_lock();
    callback          = fn;
    callback_userdata = userdata;
    drop_lock();
}

static const char *base_name(const char *path)
{
    const char *base = path;
    for (const char *p = path; *p; p++)
        if (*p == '/' || *p == '\\')
            base = p + 1;
    return base;
}

void dino_log_write(dino_log_level_t level, const char *file, int line, const char *fmt, ...)
{
    if (level < dino_log_get_level() || level >= DINO_LOG_LEVEL_OFF || level < 0)
        return;
    // Callable from users' own wrappers, which may pass anything.
    if (!file)
        file = "?";
    if (!fmt)
        fmt = "";

    int  saved_errno = errno;
    char buf[LINE_BYTES];

    struct timespec now = { 0, 0 };
    timespec_get(&now, TIME_UTC);
    unsigned ms
        = (unsigned)(((uint64_t)now.tv_sec * 1000 + (uint64_t)now.tv_nsec / 1000000) % MS_PER_DAY);
    int prefix = snprintf(buf, sizeof buf, "%02u:%02u:%02u.%03u [%c] %s:%d: ", ms / 3600000,
        ms / 60000 % 60, ms / 1000 % 60, ms % 1000, level_letters[level], base_name(file), line);
    if (prefix < 0)
        prefix = 0;
    if ((size_t)prefix < sizeof buf)
    {
        va_list args;
        va_start(args, fmt);
        vsnprintf(buf + prefix, sizeof buf - (size_t)prefix, fmt, args);
        va_end(args);
    }

    // Some C libraries return -1 on truncation and leave the buffer unterminated.
    buf[sizeof buf - 1] = '\0';
    size_t len          = strlen(buf);
    if (len == 0 || buf[len - 1] != '\n')
    {
        if (len == sizeof buf - 1)
            len--;
        buf[len++] = '\n';
    }

    take_lock();
    if (callback)
    {
        // The message alone: the callback's sink adds its own time and level.
        buf[len - 1]        = '\0'; // the newline
        const char *message = (size_t)prefix < len ? buf + prefix : "";
        callback(level, base_name(file), line, message, callback_userdata);
    }
    else
    {
        FILE *out = output ? output : stderr;
        fwrite(buf, 1, len, out);
        fflush(out);
    }
    drop_lock();
    errno = saved_errno;
}
