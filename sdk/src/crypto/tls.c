#include <dino/util/tls.h>

#include <limits.h>
#include <mbedtls/net_sockets.h>
#include <mbedtls/ssl.h>
#include <stdint.h>

#include <dino/core/error.h>

// The socket itself is the context: no state to allocate or free.
static int tls_send(void *ctx, const unsigned char *buf, size_t len)
{
    int n = dino_socket_send((dino_socket_t)(uintptr_t)ctx, buf, len < INT_MAX ? len : INT_MAX, 0);
    if (n >= 0)
        return n;
    switch (dino_error())
    {
    case DINO_EAGAIN:
        return MBEDTLS_ERR_SSL_WANT_WRITE;
    case DINO_ECONNRESET:
    case DINO_EPIPE:
        return MBEDTLS_ERR_NET_CONN_RESET;
    default:
        return MBEDTLS_ERR_NET_SEND_FAILED;
    }
}

static int tls_recv(void *ctx, unsigned char *buf, size_t len)
{
    int n = dino_socket_recvfrom(
        (dino_socket_t)(uintptr_t)ctx, buf, len < INT_MAX ? len : INT_MAX, 0, NULL, NULL);
    if (n >= 0)
        return n;
    switch (dino_error())
    {
    case DINO_EAGAIN:
        return MBEDTLS_ERR_SSL_WANT_READ;
    case DINO_ETIMEDOUT:
        return MBEDTLS_ERR_SSL_TIMEOUT;
    case DINO_ECONNRESET:
        return MBEDTLS_ERR_NET_CONN_RESET;
    default:
        return MBEDTLS_ERR_NET_RECV_FAILED;
    }
}

void dino_tls_set_socket(struct mbedtls_ssl_context *ssl, dino_socket_t sock)
{
    mbedtls_ssl_set_bio(ssl, (void *)(uintptr_t)sock, tls_send, tls_recv, NULL);
}
