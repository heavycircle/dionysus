// The TLS half of the mbedTLS configuration dino_crypto is built with
// (docs/sdk/tls.md): a TLS 1.2 and 1.3 client, with RSA and ECDSA
// certificates. Every program that includes an mbedTLS header sees it too,
// through MBEDTLS_CONFIG_FILE, so the headers and the library agree.
#ifndef DINO_MBEDTLS_CONFIG_H
#define DINO_MBEDTLS_CONFIG_H

#define MBEDTLS_SSL_TLS_C
#define MBEDTLS_SSL_CLI_C
// No server: the handshake would link its code into every client (13 KB).
#define MBEDTLS_SSL_PROTO_TLS1_2
#define MBEDTLS_SSL_PROTO_TLS1_3
#define MBEDTLS_SSL_TLS1_3_KEY_EXCHANGE_MODE_EPHEMERAL_ENABLED
#define MBEDTLS_SSL_TLS1_3_COMPATIBILITY_MODE
#define MBEDTLS_KEY_EXCHANGE_ECDHE_ECDSA_ENABLED
#define MBEDTLS_KEY_EXCHANGE_ECDHE_RSA_ENABLED
#define MBEDTLS_SSL_EXTENDED_MASTER_SECRET
#define MBEDTLS_SSL_SERVER_NAME_INDICATION
#define MBEDTLS_SSL_ALPN
#define MBEDTLS_SSL_KEEP_PEER_CERTIFICATE
#define MBEDTLS_X509_USE_C
#define MBEDTLS_X509_CRT_PARSE_C
#define MBEDTLS_X509_RSASSA_PSS_SUPPORT
// No mbedtls_x509_crt_info(): its text costs size in every program.
#define MBEDTLS_X509_REMOVE_INFO
// mbedtls_strerror(), linked only into programs that call it.
#define MBEDTLS_ERROR_C

#endif
