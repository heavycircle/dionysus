#ifndef DINO_UTIL_TLS_H
#define DINO_UTIL_TLS_H

#include <dino/core/network.h>

#ifdef __cplusplus
extern "C"
{
#endif

// mbedTLS's own types (<mbedtls/ssl.h>, <mbedtls/x509_crt.h>), which programs
// include themselves; declared here so this header needs no mbedTLS paths.
struct mbedtls_ssl_context;
struct mbedtls_x509_crt;

/**
 * Carry a TLS connection over a dino socket: mbedTLS reads and writes through
 * dino_socket_send and dino_socket_recvfrom. Link dino_crypto. Since 1.3.
 *
 * Works with blocking and non-blocking sockets, and so with the event loop: on
 * a non-blocking socket mbedtls_ssl_handshake, _read and _write return
 * MBEDTLS_ERR_SSL_WANT_READ or MBEDTLS_ERR_SSL_WANT_WRITE until the socket is
 * ready. A receive timeout (dino_socket_set_timeouts) ends a read with
 * MBEDTLS_ERR_SSL_TIMEOUT; a reset connection gives MBEDTLS_ERR_NET_CONN_RESET.
 *
 * @param  ssl   A context set up with mbedtls_ssl_setup.
 * @param  sock  A connected stream socket. It stays the caller's to close,
 *               after mbedtls_ssl_free.
 */
void dino_tls_set_socket(struct mbedtls_ssl_context *ssl, dino_socket_t sock);

/**
 * Add the operating system's trusted root certificates to a chain, for
 * mbedtls_ssl_conf_ca_chain. Link dino_crypto. Since 1.3.
 *
 * On Linux the file in SSL_CERT_FILE, else the first CA bundle found where
 * distributions keep it (/etc/ssl/certs/ca-certificates.crt and others). On
 * macOS the same, where /etc/ssl/cert.pem holds Apple's roots but not ones
 * added to the Keychain. On Windows the certificates of the system's ROOT
 * store. Certificates mbedTLS
 * can't parse are skipped.
 *
 * @param  chain  An initialized mbedtls_x509_crt.
 * @return How many certificates were added; -1 (dino_error() DINO_ENOENT) when
 *         there was none to add.
 */
int dino_tls_load_system_ca(struct mbedtls_x509_crt *chain);

#ifdef __cplusplus
}
#endif

#endif // DINO_UTIL_TLS_H
