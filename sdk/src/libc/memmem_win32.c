#include <string.h>

// MinGW has no memmem. shortcut: memchr then memcmp, quadratic on input built
// to defeat it; port musl's two-way search if a caller needs the bound.
void *memmem(const void *haystack, size_t haystack_len, const void *needle, size_t needle_len)
{
    const unsigned char *h = haystack, *nd = needle;
    if (needle_len == 0)
        return (void *)h;
    if (haystack_len < needle_len)
        return NULL;
    const unsigned char *last = h + (haystack_len - needle_len);
    for (const unsigned char *p = h; p <= last; p++)
    {
        p = memchr(p, nd[0], (size_t)(last - p) + 1);
        if (!p)
            return NULL;
        if (memcmp(p, nd, needle_len) == 0)
            return (void *)p;
    }
    return NULL;
}
