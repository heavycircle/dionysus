// TLS through dino sockets: handshakes between a client and a server on
// loopback. The server needs a build with server support (CMakeLists.txt).
#include <mbedtls/error.h>
#include <mbedtls/pk.h>
#include <mbedtls/ssl.h>
#include <mbedtls/x509_crt.h>
#include <poll.h>
#include <psa/crypto.h>
#include <pthread.h>
#include <string.h>
#include <utest.h>

#include <dino/core/network.h>
#include <dino/util/tls.h>

#include "net_helpers.h"
#include "tls_test_keys.h"

// A server on 127.0.0.1 that answers one connection on its own thread: the
// handshake, then one message echoed back.
struct server
{
    dino_socket_t listener;
    const char   *cert, *key;
    int           max_tls12;
    int           handshake; // mbedtls_ssl_handshake's result
};

static int parse(mbedtls_x509_crt *crt, const char *pem)
{
    return mbedtls_x509_crt_parse(crt, (const unsigned char *)pem, strlen(pem) + 1);
}

static void *serve(void *arg)
{
    struct server *s    = arg;
    dino_socket_t  sock = dino_socket_accept(s->listener, NULL, NULL);
    if (sock == DINO_INVALID_SOCKET)
        return NULL;
    mbedtls_x509_crt    cert;
    mbedtls_pk_context  key;
    mbedtls_ssl_config  conf;
    mbedtls_ssl_context ssl;
    mbedtls_x509_crt_init(&cert);
    mbedtls_pk_init(&key);
    mbedtls_ssl_config_init(&conf);
    mbedtls_ssl_init(&ssl);
    if (parse(&cert, s->cert) == 0
        && mbedtls_pk_parse_key(&key, (const unsigned char *)s->key, strlen(s->key) + 1, NULL, 0)
            == 0
        && mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_SERVER, MBEDTLS_SSL_TRANSPORT_STREAM,
               MBEDTLS_SSL_PRESET_DEFAULT)
            == 0
        && mbedtls_ssl_conf_own_cert(&conf, &cert, &key) == 0)
    {
        if (s->max_tls12)
            mbedtls_ssl_conf_max_tls_version(&conf, MBEDTLS_SSL_VERSION_TLS1_2);
        if (mbedtls_ssl_setup(&ssl, &conf) == 0)
        {
            dino_tls_set_socket(&ssl, sock);
            s->handshake = mbedtls_ssl_handshake(&ssl);
            unsigned char buf[64];
            int           n = s->handshake == 0 ? mbedtls_ssl_read(&ssl, buf, sizeof(buf)) : -1;
            if (n > 0)
                mbedtls_ssl_write(&ssl, buf, (size_t)n);
            mbedtls_ssl_close_notify(&ssl);
        }
    }
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    mbedtls_pk_free(&key);
    mbedtls_x509_crt_free(&cert);
    dino_socket_close(sock);
    return NULL;
}

// A client that trusts ca and expects hostname; its handshake result, and the
// version it got and the echo it read when that succeeded.
struct client
{
    const char *ca, *hostname;
    int         nonblocking;
    int         handshake;
    char        version[16];
    char        echo[16];
};

static int wait_for(dino_socket_t sock, int result)
{
    struct pollfd p = { (int)sock, result == MBEDTLS_ERR_SSL_WANT_READ ? POLLIN : POLLOUT, 0 };
    return poll(&p, 1, 5000);
}

// 0 when the connection could be set up at all; what happened over it is in
// *srv and *c. Plain checks: utest's macros only work in a test's own body.
static int run(struct server *srv, struct client *c)
{
    if (psa_crypto_init() != PSA_SUCCESS)
        return -1;
    srv->listener = bound_socket(AF_INET, SOCK_STREAM, "127.0.0.1", 1);
    pthread_t thread;
    if (srv->listener == DINO_INVALID_SOCKET || pthread_create(&thread, NULL, serve, srv) != 0)
        return -1;

    int           setup = 0;
    dino_socket_t sock  = dino_socket_create(AF_INET, SOCK_STREAM, 0);
    if (connect_to(sock, "127.0.0.1", local_port(srv->listener)) != 0
        || (c->nonblocking && dino_socket_set_nonblocking(sock, 1) != 0))
        setup = -1;
    mbedtls_x509_crt    ca;
    mbedtls_ssl_config  conf;
    mbedtls_ssl_context ssl;
    mbedtls_x509_crt_init(&ca);
    mbedtls_ssl_config_init(&conf);
    mbedtls_ssl_init(&ssl);
    if (setup == 0
        && (parse(&ca, c->ca) != 0
            || mbedtls_ssl_config_defaults(&conf, MBEDTLS_SSL_IS_CLIENT,
                   MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT)
                != 0))
        setup = -1;
    mbedtls_ssl_conf_authmode(&conf, MBEDTLS_SSL_VERIFY_REQUIRED);
    mbedtls_ssl_conf_ca_chain(&conf, &ca, NULL);
    if (setup == 0
        && (mbedtls_ssl_setup(&ssl, &conf) != 0
            || mbedtls_ssl_set_hostname(&ssl, c->hostname) != 0))
        setup = -1;

    if (setup == 0)
    {
        dino_tls_set_socket(&ssl, sock);
        int r;
        while ((r = mbedtls_ssl_handshake(&ssl)) == MBEDTLS_ERR_SSL_WANT_READ
            || r == MBEDTLS_ERR_SSL_WANT_WRITE)
            if (wait_for(sock, r) != 1)
                break;
        c->handshake = r;
        if (r == 0)
        {
            strncpy(c->version, mbedtls_ssl_get_version(&ssl), sizeof(c->version) - 1);
            while ((r = mbedtls_ssl_write(&ssl, (const unsigned char *)"hello", 5))
                    == MBEDTLS_ERR_SSL_WANT_WRITE
                || r == MBEDTLS_ERR_SSL_WANT_READ)
                wait_for(sock, r);
            // TLS 1.3 servers may send tickets first, which a read skips over.
            while ((r = mbedtls_ssl_read(&ssl, (unsigned char *)c->echo, sizeof(c->echo) - 1))
                    == MBEDTLS_ERR_SSL_WANT_READ
                || r == MBEDTLS_ERR_SSL_WANT_WRITE
                || r == MBEDTLS_ERR_SSL_RECEIVED_NEW_SESSION_TICKET)
                wait_for(sock, r);
            mbedtls_ssl_close_notify(&ssl);
        }
    }
    mbedtls_ssl_free(&ssl);
    mbedtls_ssl_config_free(&conf);
    mbedtls_x509_crt_free(&ca);
    dino_socket_close(sock);
    pthread_join(thread, NULL);
    dino_socket_close(srv->listener);
    mbedtls_psa_crypto_free();
    return setup;
}

UTEST(tls, tls13_with_an_ecdsa_certificate)
{
    struct server srv = { DINO_INVALID_SOCKET, EC, EC_KEY, 0, -1 };
    struct client c   = { EC_CA, "localhost", 0, -1, "", "" };
    ASSERT_EQ(0, run(&srv, &c));
    EXPECT_EQ(0, c.handshake);
    EXPECT_EQ(0, srv.handshake);
    EXPECT_STREQ("TLSv1.3", c.version);
    EXPECT_STREQ("hello", c.echo);
}

UTEST(tls, tls12_with_an_rsa_certificate)
{
    struct server srv = { DINO_INVALID_SOCKET, RSA, RSA_KEY, 1, -1 };
    struct client c   = { RSA_CA, "localhost", 0, -1, "", "" };
    ASSERT_EQ(0, run(&srv, &c));
    EXPECT_EQ(0, c.handshake);
    EXPECT_STREQ("TLSv1.2", c.version);
    EXPECT_STREQ("hello", c.echo);
}

UTEST(tls, non_blocking_socket)
{
    struct server srv = { DINO_INVALID_SOCKET, EC, EC_KEY, 0, -1 };
    struct client c   = { EC_CA, "localhost", 1, -1, "", "" };
    ASSERT_EQ(0, run(&srv, &c));
    EXPECT_EQ(0, c.handshake);
    EXPECT_STREQ("hello", c.echo);
}

// The checks a client must not skip: the hostname, and who signed the certificate.
UTEST(tls, refuses_the_wrong_hostname_or_ca)
{
    struct server srv = { DINO_INVALID_SOCKET, EC, EC_KEY, 0, -1 };
    struct client c   = { EC_CA, "example.com", 0, -1, "", "" };
    ASSERT_EQ(0, run(&srv, &c));
    EXPECT_EQ(MBEDTLS_ERR_X509_CERT_VERIFY_FAILED, c.handshake);
    struct server srv2 = { DINO_INVALID_SOCKET, EC, EC_KEY, 0, -1 };
    struct client c2   = { RSA_CA, "localhost", 0, -1, "", "" };
    ASSERT_EQ(0, run(&srv2, &c2));
    EXPECT_EQ(MBEDTLS_ERR_X509_CERT_VERIFY_FAILED, c2.handshake);
}

UTEST_MAIN()
