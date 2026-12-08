// An HTTPS request: dino_crypto (docs/sdk/tls.md). With a host argument it
// fetches that host's headers; with none it only loads the trusted certificates.
#include <mbedtls/ssl.h>
#include <netdb.h>
#include <psa/crypto.h>
#include <stdio.h>

#include <dino/core/network.h>
#include <dino/util/tls.h>

static int https_get(const char *host, mbedtls_x509_crt *ca)
{
    struct addrinfo hints = { 0 }, *ai;
    hints.ai_socktype     = SOCK_STREAM;
    if (getaddrinfo(host, "443", &hints, &ai) != 0)
        return -1;
    dino_socket_t sock = dino_socket_create(ai->ai_family, SOCK_STREAM, 0);
    int           ok   = sock != DINO_INVALID_SOCKET
        && dino_socket_connect(sock, ai->ai_addr, (socklen_t)ai->ai_addrlen) == 0;
    freeaddrinfo(ai);

    mbedtls_ssl_config  conf;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_config_init(&conf);
    mbedtls_ssl_init(&ssl);
    ok = ok
        && mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM,
               MBEDTLS_SSL_PRESET_DEFAULT)
            == 0;
    mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
    mbedtls_ssl_conf_ca_chain(&conf, ca, NULL);
    ok = ok && mbedtls_ssl_setup(&ssl, &conf) == 0 && mbedtls_ssl_set_hostname(&ssl, host) == 0;
    if (ok)
    {
        dino_tls_set_socket(&ssl, sock);
        int r = mbedtls_ssl_handshake(&ssl);
        if (r != 0)
        {
            fprintf(stderr, "handshake failed: -0x%04x\n", (unsigned)-r);
            ok = 0;
        }
    }
    if (ok)
    {
        char request[256];
        int  n = snprintf(request, sizeof(request), "HEAD / HTTP/1.0\r\nHost: %s\r\n\r\n", host);
        // A write may send only part of the buffer: loop until all of it is sent.
        const unsigned char *p = (const unsigned char *)request;
        while (ok && n > 0)
        {
            int w = mbedtls_ssl_write(&ssl, p, (size_t)n);
            if (w < 0)
            {
                fprintf(stderr, "write failed: -0x%04x\n", (unsigned)-w);
                ok = 0;
            }
            else
            {
                p += w;
                n -= w;
            }
        }
        unsigned char reply[512];
        while (ok
            && ((n = mbedtls_ssl_read(&ssl, reply, sizeof(reply))) > 0
                || n == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET))
            if (n > 0)
                fwrite(reply, 1, (size_t)n, stdout);
        mbedtls_ssl_close_notify(&ssl);
    }
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    if (sock != DINO_INVALID_SOCKET)
        dino_socket_close(sock);
    return ok ? 0 : -1;
}

int main(int argc, char **argv)
{
    if (psa_crypto_init() != PSA_SUCCESS)
        return 1;
    mbedtls_x509_crt ca;
    mbedtls_x509_crt_init(&ca);
    int loaded = dino_tls_load_system_ca(&ca);
    int status = loaded > 0 && (argc < 2 || https_get(argv[1], &ca) == 0) ? 0 : 1;
    mbedtls_x509_crt_free(&ca);
    mbedtls_psa_crypto_free();
    return status;
}
