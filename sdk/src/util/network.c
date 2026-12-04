#include <dino/util/network.h>

#include <limits.h>

int dino_socket_send_all(dino_socket_t sock, const void *buf, size_t len)
{
    const char *p = buf;
    while (len > 0)
    {
        int n = dino_socket_send(sock, p, len, 0);
        if (n < 0)
            return -1;
        p += n;
        len -= (size_t)n;
    }
    return 0;
}

int dino_socket_recv_exact(dino_socket_t sock, void *buf, size_t len)
{
    // The count comes back as an int: no more than that in one call.
    if (len > INT_MAX)
        len = INT_MAX;
    char  *p   = buf;
    size_t got = 0;
    while (got < len)
    {
        int n = dino_socket_recvfrom(sock, p + got, len - got, 0, NULL, NULL);
        if (n < 0)
            return -1;
        if (n == 0)
            break;
        got += (size_t)n;
    }
    return (int)got;
}
