#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

// MinGW has neither. As glibc's and musl's: the buffer grows as needed, keeps
// the delimiter, and is NUL-terminated; -1 at end of file with nothing read.
// Both calls go through this, not getline through getdelim: clang's analyzer
// knows libc's getdelim reallocates *lineptr and would count it twice.
static ssize_t read_until(char **lineptr, size_t *n, int delim, FILE *stream)
{
    if (!lineptr || !n || !stream)
    {
        errno = EINVAL;
        return -1;
    }
    char  *buf = *lineptr;
    size_t cap = buf ? *n : 0, len = 0;
    int    c, out_of_memory        = 0;
    _lock_file(stream);
    while ((c = _getc_nolock(stream)) != EOF)
    {
        if (len + 2 > cap) // this byte and the NUL
        {
            size_t size  = cap > 64 ? cap * 2 : 128;
            char  *grown = size > cap && size <= PTRDIFF_MAX ? realloc(buf, size) : NULL;
            if (!grown)
            {
                out_of_memory = 1;
                break;
            }
            buf = grown;
            cap = size;
        }
        buf[len++] = (char)c;
        if (c == delim)
            break;
    }
    _unlock_file(stream);
    // What was read stays in the buffer, which is the caller's to free.
    *lineptr = buf;
    *n       = cap;
    if (out_of_memory)
        errno = ENOMEM;
    if (len == 0 || out_of_memory)
        return -1;
    buf[len] = '\0';
    return (ssize_t)len;
}

ssize_t getdelim(char **lineptr, size_t *n, int delim, FILE *stream)
{
    return read_until(lineptr, n, delim, stream);
}

ssize_t getline(char **lineptr, size_t *n, FILE *stream)
{
    return read_until(lineptr, n, '\n', stream);
}
