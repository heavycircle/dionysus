# Files

`#include <dino/core/fs.h>` · `dino_core`

Most file work needs nothing from the SDK: `fopen`, `fread`, `fwrite` and `fclose` from `stdio.h`
behave the same on every target (see [dino vs libc](libc.md)), with UTF-8 paths on Windows too (see [UTF-8 on Windows](#utf-8-on-windows)). So do `rename` and `remove`, which the SDK makes behave on Windows as on Linux (see [renaming and removing](#renaming-and-removing)), and `fsync`, which it defines there (see [writing to disk](#writing-to-disk)). This module covers what's left: file sizes over 2 GB, creating directories, the temporary directory and the program's own path, and stdio for programs the kernel starts.

## File sizes over 2 GB

On Windows, `long` is 32 bits even on 64-bit systems, so `ftell` and `fseek` fail on files of 2 GB
or more, and `stat`'s size can be truncated. `dino_file_size` works for files of any size, and
takes UTF-8 paths on Windows too:

```c
#include <inttypes.h>
#include <stdio.h>

#include <dino/core/fs.h>

int main(void)
{
    const char *path = "dino_fs_doc_example.tmp";
    FILE       *f    = fopen(path, "wb");
    if (!f)
        return 1;
    fputs("twelve bytes", f);
    fclose(f);

    uint64_t size;
    if (dino_file_size(path, &size) != 0)
        return 1;
    printf("%s is %" PRIu64 " bytes\n", path, size);
    remove(path);

    // A missing file is an error, not a size of 0.
    int missing = dino_file_size(path, &size);
    return size == 0 && missing == -1 ? 0 : 1;
}
```

| Function                                               | Returns                                                                                                                                                                    |
| ------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `int dino_file_size(const char *path, uint64_t *size)` | `0` with the size in `*size`; `-1` (and `*size` 0) if the file doesn't exist, isn't a regular file (a directory, for example), can't be examined, or for a `NULL` argument |

A symbolic link reports the size of the file it points to, on Windows as on Linux. A link to a
directory, or one whose target is gone, fails as the directory or the missing file would.

## Renaming and removing

Use the C library's `rename` and `remove`; they behave as on Linux on every target. On Windows the UCRT's own versions differ, so the SDK defines them there under the same names: `rename` replaces a file already at the destination, so the usual save (write `conf.tmp`, then rename it over `conf`) works every time, and `remove` deletes a read-only file and an empty directory too. Both set `errno` as Linux would (`ENOENT`, `EACCES`, `ENOTEMPTY`, `EXDEV`, ...).

```c
FILE *f = fopen("conf.tmp", "wb");
/* ... write it, check fclose ... */
if (rename("conf.tmp", "conf") != 0)
    perror("save failed");
```

- **Open files on Windows** can't be renamed or removed while open, by this program or another, unless they were opened with delete sharing, which `fopen` doesn't do. Close the file first.
- **Replacing a directory** with `rename` works on Linux and macOS when the destination is an empty directory; Windows refuses. Rename directories only to new names.
- **Opting out:** a project with its own Windows `rename` or `remove` sets `DINO_NO_LIBC_SHIMS` before `project()` (see [projects](../guide/projects.md)).

## Writing to disk

`fclose` hands the data to the operating system, which writes it to the disk later; a power cut before then loses it. `fsync` from `<unistd.h>` waits until it's on the disk. Call `fflush` first, so the bytes still in the `FILE`'s buffer reach the system too. MinGW has no `fsync`, so the SDK defines it on Windows (from 1.2), over `FlushFileBuffers`.

The save from [renaming and removing](#renaming-and-removing), safe against a power cut:

```c
FILE *f = fopen("conf.tmp", "wb");
/* ... write it ... */
if (fflush(f) != 0 || fsync(fileno(f)) != 0 || fclose(f) != 0)
    perror("save failed");
else if (rename("conf.tmp", "conf") != 0)
    perror("save failed");
```

- **Errors** are Linux's: `EBADF` for a descriptor that isn't open, and `EINVAL` for a pipe, socket or terminal, which have nothing to write to disk. macOS 15 says `ENOTSUP` for a pipe.
- **A file open only for reading:** Linux and macOS flush the file through it, but Windows flushes only through a descriptor that can write, and fails with `EBADF`. Call `fsync` on the descriptor that wrote.
- **Opting out:** a project with its own Windows `fsync` (`#define fsync _commit`, say) keeps working; to leave the SDK's out, set `DINO_NO_LIBC_SHIMS` before `project()`.

## Locking a file

`flock` from `<sys/file.h>` locks a whole file, for a pid file or to keep a second copy of a program from running. MinGW has no `flock`, so the SDK defines it on Windows (from 1.2), over `LockFileEx`.

```c
#include <stdio.h>
#include <sys/file.h>

FILE *f = fopen("app.lock", "w");
if (!f || flock(fileno(f), LOCK_EX | LOCK_NB) != 0)
    return fprintf(stderr, "already running\n"), 1;
/* ... keep f open while the program runs: closing it releases the lock ... */
```

- **Operations:** `LOCK_SH` (shared: any number of holders), `LOCK_EX` (exclusive), `LOCK_UN` (release), with `LOCK_NB` to fail with `EWOULDBLOCK` instead of waiting.
- **Advisory everywhere:** a lock only stops other `flock` calls. Reading and writing the file still work for everyone. Windows' own file locks would block them, so the SDK locks a byte far past the end of the file instead. Programs that lock the file with `LockFileEx` themselves don't see it.
- **Per open file:** a lock belongs to the `fopen` or `open` that took it, not to the process, so a second `fopen` of the same file in the same program conflicts with it. Closing the file releases it, and so does the program ending.
- **Changing** a shared lock to an exclusive one releases it first, on every platform, so another process can get in between. On Windows, asking again for the lock already held does the same: it is released and taken again.
- **Opting out:** `DINO_NO_LIBC_SHIMS` before `project()` leaves the SDK's `flock` out.

## Memory-mapped files

`mmap` from `<sys/mman.h>` maps a file into memory, to read or change it in place. MinGW has no `<sys/mman.h>`, so the SDK provides it on Windows (from 1.3), with `mmap`, `munmap` and `msync` over `CreateFileMapping` and `MapViewOfFile`.

```c
#include <stdio.h>
#include <sys/mman.h>
#include <sys/stat.h>

FILE       *f = fopen("data.bin", "rb");
struct stat st;
if (!f || fstat(fileno(f), &st) != 0 || st.st_size == 0)
    return 1;
const char *data = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_SHARED, fileno(f), 0);
fclose(f); // the mapping stays
if (data == MAP_FAILED)
    return 1;
/* ... read data[0] to data[st.st_size - 1] ... */
munmap((void *)data, (size_t)st.st_size);
```

- **What works everywhere:** `MAP_SHARED` (changes reach the file) and `MAP_PRIVATE` (changes stay in the process) on files, `MAP_ANONYMOUS` for zeroed memory, `PROT_READ`, `PROT_WRITE` and `PROT_NONE`. `PROT_EXEC` works on Windows for `MAP_ANONYMOUS` only: Windows maps a file executable only through a handle opened for execution, which `open` and `fopen` don't ask for. The offset is a multiple of the page size, `sysconf(_SC_PAGESIZE)`, everywhere. Windows' own views start at multiples of 64 KiB, and the SDK hides that.
- **Within the file:** on Windows a mapping can't reach past the end of the file, and fails with `ENXIO`. Linux and macOS map it and fault on access there. Map at most the file's size, and grow the file first (`ftruncate`, or writing to it) to map more.
- **`munmap`** takes the address `mmap` returned. On Windows it releases the whole mapping whatever the length; Linux and macOS can release part of one. `MAP_FIXED` fails with `EINVAL` on Windows.
- **`msync(addr, len, MS_SYNC)`** writes the changed pages to the file. For them to reach the disk on Windows as well, also call `fsync` on the file.
- **While it's mapped,** Windows can't delete the file or make it shorter. Unmap it first.
- **Opting out:** `DINO_NO_LIBC_SHIMS` before `project()` leaves the SDK's `mmap`, `munmap` and `msync` out.

## Creating directories

Use POSIX's `mkdir(path, mode)` from `<sys/stat.h>`. On Windows MinGW's `mkdir` takes the path alone, since Windows has no permission bits, so `mkdir(path, 0755)` wouldn't compile there: the SDK defines the two-argument form, which takes UTF-8 paths, ignores `mode`, and sets `errno` as Linux would (`EEXIST`, `ENOENT`, `ENOTDIR`, ...). MinGW's own one-argument `mkdir(path)` keeps working too. Since 1.0.

It's a macro, since C can't declare a second `mkdir`, which shows in a few places:

- **A project's own `mkdir` macro** wins when it's defined before `<sys/stat.h>` is included; defined after, it redefines the SDK's (a `-Wmacro-redefined` warning). Wrap it in `#ifndef mkdir`, or turn the SDK's off.
- **A member called `mkdir`**, such as `ops->mkdir(path, mode)` in a table of functions, is caught by the macro too. Call it as `(ops->mkdir)(path, mode)`.
- **Taking `mkdir`'s address** (instead of calling it) gets MinGW's one-argument version.
- **Turning it off:** set `DINO_NO_MKDIR_SHIM` before `project()` to leave only this one out, or `DINO_NO_LIBC_SHIMS` for every shim (see [projects](../guide/projects.md)).

To create every missing directory on the way, as `mkdir -p` does, use `dino_mkdir_p` from `dino/util/fs.h` (`dino_util`). A directory that already exists is fine, and on Windows it takes either separator and a drive (`C:\`) or share (`\\server\share\`) at the start.

```c
#include <stdio.h>
#include <sys/stat.h>

#include <dino/core/error.h>
#include <dino/util/fs.h>

if (dino_mkdir_p("out/logs/2026", 0755) != 0)
    fprintf(stderr, "can't create out/logs/2026: %s\n", dino_error_message(dino_error()));
```

| Function                                                             | Returns                                                                                                     |
| -------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `int dino_mkdir_p(const char *path, mode_t mode)` (`dino/util/fs.h`) | `0`, or `-1` with `dino_error()`: `DINO_EEXIST` when a file that isn't a directory is in the way. Since 1.0 |

## The temporary directory and the program's own path

Neither has a portable name: the temporary directory is `$TMPDIR` or `/tmp` on Linux and macOS (where `$TMPDIR` is a private directory per user) and `%TMP%` or `%TEMP%` on Windows, and the running program's path is `/proc/self/exe` on Linux, `_NSGetExecutablePath` on macOS and `GetModuleFileNameW` on Windows. Both functions return like `snprintf`: they write what fits in `buf`, NUL-terminated, and return the full length, so a result at least `size` means the path was cut short.

```c
char tmp[1024];
int  len = dino_path_temp(tmp, sizeof(tmp));
if (len < 0 || (size_t)len >= sizeof(tmp))
    return 1; // failed, or longer than the buffer
```

| Function                                           | Returns                                                                                                             |
| -------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `int dino_path_temp(char *buf, size_t size)`       | The temporary directory, UTF-8, without a trailing separator; its length, or `-1`. Since 1.0                        |
| `int dino_path_executable(char *buf, size_t size)` | The running program's full path, UTF-8 (under qemu-user, the program's, not qemu's); its length, or `-1`. Since 1.0 |

Create files in the temporary directory with `mkstemp`, or a directory with `mkdtemp`, so two programs never pick the same name.

## Home, settings and data directories

Where a program keeps its files between runs has no portable name either. Since 1.2 the SDK returns each, like `dino_path_temp`: UTF-8, without a trailing separator, and `snprintf`-style.

| Function                                       | Linux and macOS                         | Windows                                   |
| ---------------------------------------------- | --------------------------------------- | ----------------------------------------- |
| `int dino_path_home(char *buf, size_t size)`   | `$HOME`, else the user's password entry | `%USERPROFILE%`                           |
| `int dino_path_config(char *buf, size_t size)` | `$XDG_CONFIG_HOME`, else `~/.config`    | `%APPDATA%`: follows the user on a domain |
| `int dino_path_data(char *buf, size_t size)`   | `$XDG_DATA_HOME`, else `~/.local/share` | `%LOCALAPPDATA%`: this machine only       |

```c
char dir[1024];
int  len = dino_path_config(dir, sizeof(dir));
if (len < 0 || (size_t)len + sizeof("/myapp") > sizeof(dir))
    return 1;
strcat(dir, "/myapp");
dino_mkdir_p(dir, 0700); // may not exist yet: create it before the first save
```

- **Settings in config, everything else in data:** a cache, a database or a log can be large, and Windows copies `%APPDATA%` to every machine the user logs on to.
- **macOS uses the XDG paths too,** not `~/Library/Application Support`, as most command-line tools there do (Neovim, for one). `XDG_CONFIG_HOME` and `XDG_DATA_HOME` move them as on Linux.
- **An XDG variable that's empty or relative** is ignored, as the XDG spec says, and the default under the home directory is used.
- **Failure:** `-1` with [`dino_error()`](error.md) of `DINO_ENOENT` when there's no home: neither `HOME` nor a password entry on Linux and macOS, or the variable unset on Windows.

## UTF-8 on Windows

Executables made with `dino_executable()` and `dino_test()` run with UTF-8 as their Windows code page, so `argv`, `fopen`, `getenv` and `printf` take and give UTF-8, as on Linux and as the SDK's own functions do. Two things make that work:

- **A manifest** linked into each Windows executable (`activeCodePage`), which Windows 10 version 1903 and later honor. Older Windows ignores it, and the C library's functions use the system's ANSI code page there; the SDK's functions take UTF-8 either way.
- **The console's code page** is set to UTF-8 while the program runs, so what it prints shows correctly, and put back as it was when it exits.
- **ANSI escape sequences** (colors, cursor movement) work in the console from 1.2, as in a Linux terminal: the SDK turns on the console's VT processing for stdout and stderr at startup, on Windows 10 and later, and puts the old mode back at exit. Check `isatty(fileno(stdout))` before printing colors, so a pipe or a file doesn't get them.

A project that links a manifest of its own sets `DINO_NO_UTF8_MANIFEST` (an executable can have only one), which also leaves out the console setup, and adds `<activeCodePage>UTF-8</activeCodePage>` to its own manifest to keep this. Executables made with plain `add_executable()` don't get it.

## Stdio for programs the kernel starts

Programs started directly by the Linux kernel (through `call_usermodehelper`, for example as a
`core_pattern` handler) get no stdin, stdout or stderr. The first files such a program opens then
become descriptors 0, 1 and 2, and a later `printf` writes into one of them.

`dino_fs_init()` points any of the three that are closed at `/dev/null` and leaves open ones alone.
It's already run before `main()` in every program that links `dino_core` (see [runtime](runtime.md)),
so you only call it yourself if you build with `DINO_NO_AUTO_RUNTIME`, or to find out whether it worked: the run before `main()` has nowhere to report a failure.

If `/dev/null` can't be opened (the kernel started the program before `/dev` existed, or it runs in a chroot without one), the closed descriptors are opened on `/` instead. Reads and writes on them fail, but they are taken, so the program's own files still can't become stdin, stdout or stderr. `dino_fs_init()` returns `-1` in that case.

| Function         | Does                                                                    | Returns                                                                              |
| ---------------- | ----------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| `dino_fs_init()` | Point closed stdio descriptors at `/dev/null`. Does nothing on Windows. | `0`, `-1` if `/dev/null` couldn't be opened (the descriptors are then opened on `/`) |

See also: [`examples/fs_example`](../../examples/fs_example/main.c).
