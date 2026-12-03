// First: on Windows it is Winsock, which must come before <windows.h>. It
// declares gethostname there.
#include <sys/socket.h>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>

#include <windows.h>
#endif

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#include <utest.h>

#include <dino/core/process.h>

// What the toolchain makes the C library agree on, so docs/sdk/libc.md can
// send users to it instead of a dino_* call.

_Static_assert(sizeof(off_t) == 8, "off_t is 64-bit on every target");
_Static_assert(sizeof(((struct stat *)0)->st_size) == 8, "st_size is 64-bit on every target");

#define BIG_FILE "test_libc_big.bin"

UTEST(libc, fseeko_and_ftello_go_past_4_gb)
{
    FILE *f = fopen(BIG_FILE, "wb");
    ASSERT_TRUE(f != NULL);
    // Seeking past the end writes nothing, so the file stays empty.
    const off_t beyond_4_gb = (off_t)5 << 30;
    EXPECT_EQ(0, fseeko(f, beyond_4_gb, SEEK_SET));
    EXPECT_EQ(beyond_4_gb, ftello(f));
    fclose(f);
    remove(BIG_FILE);
}

UTEST(libc, gmtime_r_and_localtime_r_are_declared)
{
    const time_t when = 1700000000; // 2023-11-14 22:13:20 UTC
    struct tm    tm;
    memset(&tm, 0, sizeof(tm));
    ASSERT_TRUE(gmtime_r(&when, &tm) == &tm);
    EXPECT_EQ(123, tm.tm_year);
    EXPECT_EQ(10, tm.tm_mon);
    EXPECT_EQ(14, tm.tm_mday);
    EXPECT_EQ(22, tm.tm_hour);
    EXPECT_EQ(13, tm.tm_min);
    EXPECT_EQ(20, tm.tm_sec);
    struct tm local;
    EXPECT_TRUE(localtime_r(&when, &local) == &local);
}

UTEST(libc, getpid_is_this_process)
{
    EXPECT_GT(getpid(), 0);
#ifdef _WIN32
    unsigned long id = 0;
    DINO_PLATFORM_CALL(id = GetCurrentProcessId());
    EXPECT_EQ(id, (unsigned long)getpid());
#else
    const char *const     argv[] = { "/bin/sh", "-c", "echo $PPID", NULL };
    dino_process_result_t r;
    ASSERT_EQ(0, dino_process_run(argv, NULL, &r));
    EXPECT_EQ((unsigned long)getpid(), strtoul(r.out, NULL, 10));
    dino_process_result_free(&r);
#endif
}

UTEST(libc, timespec_get_reads_the_wall_clock)
{
    time_t          before = time(NULL);
    struct timespec now    = { 0, 0 };
    ASSERT_EQ(TIME_UTC, timespec_get(&now, TIME_UTC));
    time_t after = time(NULL);
    EXPECT_GE(now.tv_sec, before);
    EXPECT_LE(now.tv_sec, after);
    EXPECT_LT(now.tv_nsec, 1000000000L);
}

// The SDK defines getentropy on Windows (sdk/src/libc), where MinGW lacks it.
UTEST(libc, getentropy_fills_up_to_256_bytes)
{
    unsigned char a[256], b[256];
    memset(a, 0, sizeof(a));
    memset(b, 0, sizeof(b));
    ASSERT_EQ(0, getentropy(a, sizeof(a)));
    ASSERT_EQ(0, getentropy(b, sizeof(b)));
    EXPECT_NE(0, memcmp(a, b, sizeof(a)));
    EXPECT_EQ(0, getentropy(a, 0));
    unsigned char big[257];
    errno = 0;
    EXPECT_EQ(-1, getentropy(big, sizeof(big)));
    EXPECT_EQ(EIO, errno);
}

// The SDK defines fsync on Windows (sdk/src/libc), where MinGW lacks it.
#define SYNC_FILE "test_libc_sync.txt"

UTEST(libc, fsync_flushes_a_file_open_for_writing)
{
    FILE *f = fopen(SYNC_FILE, "wb");
    ASSERT_TRUE(f != NULL);
    EXPECT_EQ(5u, fwrite("hello", 1, 5, f));
    EXPECT_EQ(0, fflush(f));
    EXPECT_EQ(0, fsync(fileno(f)));
    EXPECT_EQ(0, fclose(f));

    char buf[8] = { 0 };
    f           = fopen(SYNC_FILE, "rb");
    ASSERT_TRUE(f != NULL);
    EXPECT_EQ(5u, fread(buf, 1, sizeof(buf), f));
    EXPECT_STREQ("hello", buf);
    // Linux flushes through any descriptor; Windows only through one that can write.
    errno = 0;
#ifdef _WIN32
    EXPECT_EQ(-1, fsync(fileno(f)));
    EXPECT_EQ(EBADF, errno);
#else
    EXPECT_EQ(0, fsync(fileno(f)));
#endif
    fclose(f);
    remove(SYNC_FILE);
}

UTEST(libc, fsync_fails_on_a_bad_descriptor)
{
    errno = 0;
    EXPECT_EQ(-1, fsync(-1));
    EXPECT_EQ(EBADF, errno);
}

// Windows' FlushFileBuffers would block here until the reader drained the pipe.
UTEST(libc, fsync_fails_at_once_on_a_pipe)
{
    int fds[2];
#ifdef _WIN32
    ASSERT_EQ(0, _pipe(fds, 64, _O_BINARY));
#else
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wdeprecated-declarations" // a descriptor pair, not a portable pipe
    ASSERT_EQ(0, pipe(fds));
#pragma GCC diagnostic pop
#endif
    EXPECT_EQ(1, (int)write(fds[1], "x", 1));
    errno = 0;
    EXPECT_EQ(-1, fsync(fds[1]));
    EXPECT_EQ(EINVAL, errno);
    close(fds[0]);
    close(fds[1]);
}

// The SDK defines sysconf on Windows (sdk/src/libc), for the CPU counts only.
UTEST(libc, sysconf_counts_the_cpus)
{
    long online = sysconf(_SC_NPROCESSORS_ONLN);
    EXPECT_GE(online, 1);
    EXPECT_LE(online, sysconf(_SC_NPROCESSORS_CONF));
    errno = 0;
    EXPECT_EQ(-1, sysconf(-1));
    EXPECT_EQ(EINVAL, errno);
}

// Winsock's on Windows, which a socket header starts before main().
UTEST(libc, gethostname_with_a_socket_header)
{
    char name[256] = { 0 };
    ASSERT_EQ(0, gethostname(name, sizeof(name)));
    EXPECT_GT(strlen(name), 0u);
}

// The SDK defines timegm on Windows (sdk/src/libc), where MinGW lacks it.
UTEST(libc, timegm_inverts_gmtime_r)
{
    struct tm tm;
    memset(&tm, 0, sizeof(tm));
    tm.tm_year = 123; // 2023-11-14 22:13:20 UTC
    tm.tm_mon  = 10;
    tm.tm_mday = 14;
    tm.tm_hour = 22;
    tm.tm_min  = 13;
    tm.tm_sec  = 20;
    EXPECT_EQ((time_t)1700000000, timegm(&tm));
    // Out-of-range fields are normalized: November 31st is December 1st.
    tm.tm_mday = 31;
    EXPECT_EQ((time_t)1700000000 + 17 * 86400, timegm(&tm));
    EXPECT_EQ(11, tm.tm_mon);
    EXPECT_EQ(1, tm.tm_mday);
    // Past 2038, which a 32-bit time_t can't hold.
    const time_t later = (time_t)4102444800; // 2100-01-01
    struct tm    back;
    ASSERT_TRUE(gmtime_r(&later, &back) == &back);
    EXPECT_EQ(later, timegm(&back));
}

// The SDK defines ioctl on Windows (sdk/src/libc) for TIOCGWINSZ only. A file
// isn't a terminal on any target; a real console's size needs one, which CI lacks.
UTEST(libc, ioctl_tiocgwinsz_refuses_what_isnt_a_terminal)
{
    struct winsize ws;
    FILE          *f = fopen(SYNC_FILE, "wb");
    ASSERT_TRUE(f != NULL);
    errno = 0;
    EXPECT_EQ(-1, ioctl(fileno(f), TIOCGWINSZ, &ws));
    EXPECT_EQ(ENOTTY, errno);
    fclose(f);
    remove(SYNC_FILE);
    errno = 0;
    EXPECT_EQ(-1, ioctl(-1, TIOCGWINSZ, &ws));
    EXPECT_EQ(EBADF, errno);
}

UTEST_MAIN()
