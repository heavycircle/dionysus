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
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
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
#ifdef __APPLE__
    EXPECT_EQ(EINVAL, errno);
#else
    EXPECT_EQ(EIO, errno);
#endif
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
#ifdef __APPLE__ // ENOTSUP before macOS 26
    EXPECT_TRUE(errno == EINVAL || errno == ENOTSUP);
#else
    EXPECT_EQ(EINVAL, errno);
#endif
    close(fds[0]);
    close(fds[1]);
}

// The SDK defines sysconf on Windows (sdk/src/libc), for the CPU counts and
// the page size.
UTEST(libc, sysconf_counts_the_cpus)
{
    long online = sysconf(_SC_NPROCESSORS_ONLN);
    EXPECT_GE(online, 1);
    EXPECT_LE(online, sysconf(_SC_NPROCESSORS_CONF));
    long page = sysconf(_SC_PAGESIZE);
    EXPECT_GE(page, 4096);
    EXPECT_EQ(0, page & (page - 1));
    EXPECT_EQ(page, sysconf(_SC_PAGE_SIZE));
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

// The SDK defines getline and getdelim on Windows (sdk/src/libc).
#define LINES_FILE "test_libc_lines.txt"

UTEST(libc, getline_reads_lines_of_any_length)
{
    char long_line[300];
    memset(long_line, 'x', sizeof(long_line) - 1);
    long_line[sizeof(long_line) - 1] = '\0';
    FILE *f                          = fopen(LINES_FILE, "wb");
    ASSERT_TRUE(f != NULL);
    fprintf(f, "one\n\n%s\nlast", long_line);
    fclose(f);

    f = fopen(LINES_FILE, "rb");
    ASSERT_TRUE(f != NULL);
    char  *line = NULL;
    size_t size = 0;
    EXPECT_EQ(4, (int)getline(&line, &size, f));
    EXPECT_STREQ("one\n", line);
    EXPECT_EQ(1, (int)getline(&line, &size, f));
    EXPECT_STREQ("\n", line);
    EXPECT_EQ(300, (int)getline(&line, &size, f));
    EXPECT_EQ(0, strncmp(line, long_line, 299));
    EXPECT_GE(size, 301u);
    EXPECT_EQ(4, (int)getline(&line, &size, f)); // no newline at the end
    EXPECT_STREQ("last", line);
    EXPECT_EQ(-1, (int)getline(&line, &size, f));
    rewind(f);
    EXPECT_EQ(2, (int)getdelim(&line, &size, 'n', f));
    EXPECT_STREQ("on", line);
    free(line);
    fclose(f);
    remove(LINES_FILE);
    errno = 0;
    EXPECT_EQ(-1, (int)getline(NULL, &size, stdin));
    EXPECT_EQ(EINVAL, errno);
}

// The SDK defines memmem and strsep on Windows (sdk/src/libc).
UTEST(libc, memmem_finds_bytes_past_a_nul)
{
    const char hay[] = "ab\0abc\0abcd";
    EXPECT_TRUE(memmem(hay, sizeof(hay), "abc\0", 4) == hay + 3);
    EXPECT_TRUE(memmem(hay, sizeof(hay), "abcd", 4) == hay + 7);
    EXPECT_TRUE(memmem(hay, sizeof(hay), "abcde", 5) == NULL);
    EXPECT_TRUE(memmem(hay, 3, "abc", 3) == NULL);
#ifndef __APPLE__ // which finds nothing for an empty needle
    EXPECT_TRUE(memmem(hay, sizeof(hay), "", 0) == hay);
#endif
    EXPECT_TRUE(memmem(hay, 2, "abc", 3) == NULL);
}

UTEST(libc, strsep_keeps_empty_fields)
{
    char  buf[] = "a,,b;c";
    char *rest  = buf;
    EXPECT_STREQ("a", strsep(&rest, ",;"));
    EXPECT_STREQ("", strsep(&rest, ",;"));
    EXPECT_STREQ("b", strsep(&rest, ",;"));
    EXPECT_STREQ("c", strsep(&rest, ",;"));
    EXPECT_TRUE(rest == NULL);
    EXPECT_TRUE(strsep(&rest, ",;") == NULL);
}

// The SDK defines flock on Windows (sdk/src/libc), advisory as on Linux. A
// lock belongs to the open file, so two opens conflict within one process.
#define LOCK_FILE "test_libc_lock.txt"

UTEST(libc, flock_is_advisory_and_per_open_file)
{
    FILE *a = fopen(LOCK_FILE, "wb");
    FILE *b = fopen(LOCK_FILE, "rb+");
    ASSERT_TRUE(a != NULL);
    ASSERT_TRUE(b != NULL);
    EXPECT_EQ(0, flock(fileno(a), LOCK_EX | LOCK_NB));
    errno = 0;
    EXPECT_EQ(-1, flock(fileno(b), LOCK_EX | LOCK_NB));
    EXPECT_EQ(EWOULDBLOCK, errno);
    errno = 0;
    EXPECT_EQ(-1, flock(fileno(b), LOCK_SH | LOCK_NB));
    EXPECT_EQ(EWOULDBLOCK, errno);
    // Advisory: the lock doesn't stop another open from writing.
    EXPECT_EQ(4u, fwrite("data", 1, 4, b));
    EXPECT_EQ(0, fflush(b));

    // Shared locks share; exclusive waits for them all.
    EXPECT_EQ(0, flock(fileno(a), LOCK_SH));
    EXPECT_EQ(0, flock(fileno(b), LOCK_SH | LOCK_NB));
    errno = 0;
    EXPECT_EQ(-1, flock(fileno(a), LOCK_EX | LOCK_NB));
    EXPECT_EQ(EWOULDBLOCK, errno);
    EXPECT_EQ(0, flock(fileno(b), LOCK_UN));
    EXPECT_EQ(0, flock(fileno(a), LOCK_EX | LOCK_NB));
    EXPECT_EQ(0, flock(fileno(a), LOCK_UN));
    EXPECT_EQ(0, flock(fileno(a), LOCK_UN)); // not locked: still 0

    errno = 0;
    EXPECT_EQ(-1, flock(fileno(a), 0));
#ifdef __APPLE__
    EXPECT_EQ(EBADF, errno);
#else
    EXPECT_EQ(EINVAL, errno);
#endif
    errno = 0;
    EXPECT_EQ(-1, flock(-1, LOCK_EX));
    EXPECT_EQ(EBADF, errno);
    fclose(a);
    fclose(b);
    remove(LOCK_FILE);
}

// The SDK defines mmap, munmap and msync on Windows (sdk/src/libc). Windows
// views start at multiples of 64 KiB, so the offset here is one page past one:
// fine on Linux, and the shim has to map from below it.
#define MAP_FILE_NAME "test_libc_mmap.bin"
#define MAP_FILE_SIZE (2 * 65536 + 16384)

static char map_byte(long i)
{
    return (char)(i * 7 + i / 4093);
}

static char byte_in_file(long at)
{
    FILE *f = fopen(MAP_FILE_NAME, "rb");
    char  c = 0;
    if (!f)
        return 0;
    if (fseek(f, at, SEEK_SET) != 0 || fread(&c, 1, 1, f) != 1)
        c = 0;
    fclose(f);
    return c;
}

UTEST(libc, mmap_maps_a_file_shared_and_private)
{
    FILE *f = fopen(MAP_FILE_NAME, "wb");
    ASSERT_TRUE(f != NULL);
    for (long i = 0; i < MAP_FILE_SIZE; i++)
        fputc(map_byte(i), f);
    fclose(f);
    long page = sysconf(_SC_PAGESIZE);
    long off  = 65536 + page;
    f         = fopen(MAP_FILE_NAME, "rb+");
    ASSERT_TRUE(f != NULL);
    int fd = fileno(f);

    char *r = mmap(NULL, (size_t)page, PROT_READ, MAP_SHARED, fd, off);
    ASSERT_TRUE(r != MAP_FAILED);
    EXPECT_EQ(0u, (unsigned long)((size_t)r % (size_t)page));
    int same = 1;
    for (long i = 0; i < page; i++)
        same &= r[i] == map_byte(off + i);
    EXPECT_TRUE(same);
    EXPECT_EQ(0, munmap(r, (size_t)page));

    // Shared: writes reach the file.
    char *w = mmap(NULL, (size_t)page, PROT_READ | PROT_WRITE, MAP_SHARED, fd, off);
    ASSERT_TRUE(w != MAP_FAILED);
    w[1] = 'X';
    EXPECT_EQ(0, msync(w, (size_t)page, MS_SYNC));
    EXPECT_EQ(0, munmap(w, (size_t)page));
    EXPECT_EQ('X', byte_in_file(off + 1));

    // Private: writes stay in the process.
    char *p = mmap(NULL, (size_t)page, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
    ASSERT_TRUE(p != MAP_FAILED);
    p[0] = (char)(map_byte(0) + 1);
    EXPECT_EQ(0, munmap(p, (size_t)page));
    EXPECT_EQ(map_byte(0), byte_in_file(0));

    // An offset that isn't a multiple of the page size, and a length of 0.
    errno = 0;
    EXPECT_TRUE(mmap(NULL, 16, PROT_READ, MAP_SHARED, fd, 1) == MAP_FAILED);
    EXPECT_EQ(EINVAL, errno);
    errno = 0;
    EXPECT_TRUE(mmap(NULL, 0, PROT_READ, MAP_SHARED, fd, 0) == MAP_FAILED);
    EXPECT_EQ(EINVAL, errno);

    fclose(f);
    EXPECT_EQ(0, remove(MAP_FILE_NAME));
}

UTEST(libc, mmap_anonymous_memory_is_zeroed_and_writable)
{
    size_t len = 3 * (size_t)sysconf(_SC_PAGESIZE);
    char  *m   = mmap(NULL, len, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    ASSERT_TRUE(m != MAP_FAILED);
    int zero = 1;
    for (size_t i = 0; i < len; i++)
        zero &= m[i] == 0;
    EXPECT_TRUE(zero);
    memset(m, 'a', len);
    EXPECT_EQ('a', m[len - 1]);
    EXPECT_EQ(0, munmap(m, len));
}

UTEST_MAIN()
