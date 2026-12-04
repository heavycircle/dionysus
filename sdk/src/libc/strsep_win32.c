#include <string.h>

// MinGW has no strsep. Unlike strtok_r it returns empty fields: "a,,b" gives
// "a", "", "b".
char *strsep(char **stringp, const char *delim)
{
    char *s = *stringp;
    if (!s)
        return NULL;
    char *end = s + strcspn(s, delim);
    if (*end)
    {
        *end     = '\0';
        *stringp = end + 1;
    }
    else
        *stringp = NULL;
    return s;
}
