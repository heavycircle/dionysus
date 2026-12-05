#define _LARGEFILE64_SOURCE
#define _FILE_OFFSET_BITS 64

#include <dino/core/fs.h>

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifdef __APPLE__
#include <mach-o/dyld.h>
#endif

#include "error_internal.h"

int dino_file_size(const char *path, uint64_t *size)
{
    if (size)
        *size = 0;
    struct stat st;
    if (!path || !size)
        return dino__fail(DINO_EINVAL);
    if (stat(path, &st) != 0)
        return dino__fail_os();
    // A directory, a device, a pipe: there, but with no size to report.
    if (!S_ISREG(st.st_mode))
        return dino__fail(DINO_EINVAL);
    *size = (uint64_t)st.st_size;
    return 0;
}

// dino_fs_init with the device to use, so that a test can take it away.
// Internal, not API (the dino__ prefix, CONTRIBUTING.md#design-rules).
int dino__fs_init_with(const char *null_device)
{
    int rc = 0;
    // Only fill descriptors that are missing: stdio the program was started
    // with, even just stdout or stderr, must survive.
    for (int fd = 0; fd <= 2; fd++)
    {
        if (fcntl(fd, F_GETFD) != -1 || errno != EBADF)
            continue;

        int filler = open(null_device, O_RDWR);
        if (filler < 0)
        {
            // No /dev yet, or a chroot without one. The descriptor must still
            // be taken, or the program's next file gets it. A directory can
            // be opened anywhere, and reads and writes on it fail, where a
            // pipe would block or raise SIGPIPE.
            rc     = dino__fail_os();
            filler = open("/", O_RDONLY);
            if (filler < 0)
                return dino__fail_os();
        }
        if (filler != fd)
        {
            dup2(filler, fd);
            close(filler);
        }
    }

    return rc;
}

int dino_fs_init(void)
{
    return dino__fs_init_with("/dev/null");
}

// As snprintf: as much as fits, NUL-terminated, and the full length back.
static int copy_out(char *buf, size_t size, const char *text, size_t len)
{
    if (len > (size_t)INT_MAX)
        return dino__fail(DINO_EINVAL);
    if (size > 0)
        snprintf(buf, size, "%.*s", (int)len, text);
    return (int)len;
}

int dino_path_temp(char *buf, size_t size)
{
    // An empty string on every failure, as the SDK's out-parameters are.
    if (buf && size)
        buf[0] = '\0';
    if (!buf && size)
        return dino__fail(DINO_EINVAL);
    const char *dir = getenv("TMPDIR");
    if (!dir || !*dir)
        dir = "/tmp";
    size_t len = strlen(dir);
    while (len > 1 && dir[len - 1] == '/')
        len--;
    return copy_out(buf, size, dir, len);
}

// A trailing separator off, but "/" stays "/".
static int copy_dir(char *buf, size_t size, const char *dir, const char *suffix)
{
    size_t len = strlen(dir);
    while (len > 1 && dir[len - 1] == '/')
        len--;
    if (!*suffix)
        return copy_out(buf, size, dir, len);
    // "/" and ".config" make "/.config", not "//.config".
    if (len == 1)
        len = 0;
    char *path = malloc(len + strlen(suffix) + 2);
    if (!path)
        return dino__fail(DINO_ENOMEM);
    int n  = sprintf(path, "%.*s/%s", (int)len, dir, suffix);
    int rc = copy_out(buf, size, path, (size_t)n);
    free(path);
    return rc;
}

// $HOME, else the password database: a service or a container may run
// without HOME set.
static int user_dir(char *buf, size_t size, const char *xdg, const char *fallback)
{
    // An empty string on every failure, as the SDK's out-parameters are.
    if (buf && size)
        buf[0] = '\0';
    if (!buf && size)
        return dino__fail(DINO_EINVAL);
    // The XDG spec ignores a relative path, as it does an empty one.
    const char *dir = xdg ? getenv(xdg) : NULL;
    if (dir && dir[0] == '/')
        return copy_dir(buf, size, dir, "");
    const char *home = getenv("HOME");
    if (home && *home)
        return copy_dir(buf, size, home, fallback);
    char          storage[4096];
    struct passwd entry, *found = NULL;
    if (getpwuid_r(getuid(), &entry, storage, sizeof(storage), &found) != 0 || !found
        || !found->pw_dir || !*found->pw_dir)
        return dino__fail(DINO_ENOENT);
    return copy_dir(buf, size, found->pw_dir, fallback);
}

int dino_path_home(char *buf, size_t size)
{
    return user_dir(buf, size, NULL, "");
}

int dino_path_config(char *buf, size_t size)
{
    return user_dir(buf, size, "XDG_CONFIG_HOME", ".config");
}

int dino_path_data(char *buf, size_t size)
{
    return user_dir(buf, size, "XDG_DATA_HOME", ".local/share");
}

int dino_path_executable(char *buf, size_t size)
{
    // An empty string on every failure, as the SDK's out-parameters are.
    if (buf && size)
        buf[0] = '\0';
    if (!buf && size)
        return dino__fail(DINO_EINVAL);
#ifdef __APPLE__
    // The path the program was started by, which may hold symbolic links or
    // "..": resolved, as /proc/self/exe is on Linux.
    uint32_t len = 0;
    _NSGetExecutablePath(NULL, &len);
    char *given = malloc(len);
    if (!given)
        return dino__fail(DINO_ENOMEM);
    char *path = _NSGetExecutablePath(given, &len) == 0 ? realpath(given, NULL) : NULL;
    int   code = path ? 0 : dino__error_from_os();
    free(given);
    if (!path)
        return dino__fail(code ? code : DINO_EOTHER);
    int rc = copy_out(buf, size, path, strlen(path));
    free(path);
    return rc;
#else
    // readlink doesn't say whether it cut the path short: grow until it fits.
    for (size_t cap = 256; cap <= 65536; cap *= 2)
    {
        char *path = malloc(cap);
        if (!path)
            return dino__fail(DINO_ENOMEM);
        ssize_t len = readlink("/proc/self/exe", path, cap);
        if (len < 0)
        {
            int code = dino__error_from_os();
            free(path);
            return dino__fail(code);
        }
        if ((size_t)len < cap)
        {
            int rc = copy_out(buf, size, path, (size_t)len);
            free(path);
            return rc;
        }
        free(path);
    }
    return dino__fail(DINO_EINVAL);
#endif
}
