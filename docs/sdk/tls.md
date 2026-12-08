# TLS and cryptography

`#include <mbedtls/ssl.h>`, `<psa/crypto.h>`, `<dino/util/tls.h>`, `<dino/util/ascon.h>` · `dino_crypto`

A TLS 1.2 and 1.3 client, the PSA crypto API and Ascon, from [Mbed TLS](https://github.com/Mbed-TLS/mbedtls) 4.3 and [ascon-c](https://github.com/ascon/ascon-c) shipped inside the SDK. Programs call mbedTLS and PSA directly; dino adds two helpers that tie TLS to dino sockets and the system's trusted certificates, and a small Ascon API. Nothing is installed and nothing is linked unless asked for: link `dino_crypto` and it's compiled into that program alone.

```cmake
dino_executable(client src/main.c)
target_link_libraries(client PRIVATE dino_crypto)
```

A TLS client adds about 175 KB to a program (150 to 210 KB depending on the target); Ascon alone adds 2 to 4 KB.

## Example: an HTTPS request

`https_get` checks the server's certificate against the system's trusted certificates and its name against `host`, sends one request, and prints the reply. Run with no argument the program only loads the certificates, which is what CI checks on every target.

```c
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
```

`psa_crypto_init()` comes first, before any other mbedTLS or PSA call; `mbedtls_psa_crypto_free()` releases what it set up. Everything else is [mbedTLS's own API](https://mbed-tls.readthedocs.io/), unchanged.

## Example: Ascon and PSA

```c
#include <stdio.h>
#include <string.h>

#include <dino/util/ascon.h>
#include <psa/crypto.h>

int main(void)
{
    // Ascon-AEAD128: the key and nonce are 16 bytes; the output is the input plus a 16-byte tag.
    uint8_t key[DINO_ASCON_KEY_SIZE] = { 1 }, nonce[DINO_ASCON_NONCE_SIZE] = { 2 };
    uint8_t sealed[5 + DINO_ASCON_TAG_SIZE], opened[5];
    dino_ascon_encrypt(sealed, (const uint8_t *)"hello", 5, NULL, 0, nonce, key);
    if (dino_ascon_decrypt(opened, sealed, sizeof(sealed), NULL, 0, nonce, key) != 0
        || memcmp(opened, "hello", 5) != 0)
        return 1;
    sealed[0] ^= 1;
    if (dino_ascon_decrypt(opened, sealed, sizeof(sealed), NULL, 0, nonce, key) != -1)
        return 1;

    uint8_t digest[DINO_ASCON_HASH_SIZE];
    dino_ascon_hash(digest, (const uint8_t *)"hello", 5);

    // The same through PSA: SHA-256, then random bytes for the next nonce.
    uint8_t sha[32];
    size_t  len;
    if (psa_crypto_init() != PSA_SUCCESS
        || psa_hash_compute(PSA_ALG_SHA_256, (const uint8_t *)"hello", 5, sha, sizeof(sha), &len)
               != PSA_SUCCESS
        || psa_generate_random(nonce, sizeof(nonce)) != PSA_SUCCESS)
        return 1;
    mbedtls_psa_crypto_free();
    printf("ascon %02x..., sha-256 %02x...\n", digest[0], sha[0]);
    return 0;
}
```

## dino's calls

| Call                                                      | Does                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                      | Returns                                   |
| --------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------- |
| `dino_tls_set_socket(ssl, sock)`                          | Makes `ssl` read and write a connected `dino_socket_t`, blocking or not. A non-blocking socket makes mbedTLS calls return `MBEDTLS_ERR_SSL_WANT_READ` or `MBEDTLS_ERR_SSL_WANT_WRITE`: wait with [`poll`](io.md) and call again. The socket stays the caller's to close, after `mbedtls_ssl_free`.                                                                                                                                                                                                                                                        | nothing                                   |
| `dino_tls_load_system_ca(chain)`                          | Adds the system's trusted certificates to `chain`: on Linux the file in `SSL_CERT_FILE` (ignored in a setuid or setcap program, as OpenSSL does), else the first of the usual bundle paths that exists (Debian, Fedora, openSUSE, Alpine); on macOS the same, where `/etc/ssl/cert.pem` holds Apple's roots but not certificates added to the Keychain; on Windows the `ROOT` certificate store, which Windows fills as it needs roots, so a fresh install or container may lack one a browser would fetch. Certificates mbedTLS can't parse are skipped. | the number added; `-1` with `DINO_ENOENT` |
| `dino_ascon_encrypt(out, in, len, ad, adlen, nonce, key)` | Ascon-AEAD128 ([NIST SP 800-232](https://csrc.nist.gov/pubs/sp/800/232/final)): `len + DINO_ASCON_TAG_SIZE` bytes to `out`, which may be `in`. Never reuse a nonce with the same key.                                                                                                                                                                                                                                                                                                                                                                     | nothing                                   |
| `dino_ascon_decrypt(out, in, len, ad, adlen, nonce, key)` | Checks the tag and writes `len - DINO_ASCON_TAG_SIZE` bytes to `out`. On failure `out` is zeroed, never left holding unauthenticated data.                                                                                                                                                                                                                                                                                                                                                                                                                | `0`; `-1` when the tag or length is wrong |
| `dino_ascon_hash(out, in, len)`                           | Ascon-Hash256: `DINO_ASCON_HASH_SIZE` (32) bytes to `out`.                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                | nothing                                   |

## What's in the configuration

The library is built from one fixed configuration, so every program links the same thing and only pays for what it calls:

- **TLS:** 1.2 and 1.3, client only, with ECDHE key exchange, RSA (PKCS#1 v1.5 and PSS) and ECDSA certificates, SNI, ALPN and the extended master secret. A TLS server needs a build with `MBEDTLS_SSL_SRV_C`, which the shipped library leaves out: the handshake would link the server code into every client too (about 13 KB). Ask in an issue if you need one.
- **Ciphers:** AES-GCM and ChaCha20-Poly1305; SHA-256, SHA-384 and SHA-512; HMAC and HKDF. SHA-1 too, so roots signed with it still load (mbedTLS refuses SHA-1 signatures on the certificates below a root).
- **Keys:** ECDH and ECDSA on P-256, P-384, P-521 and X25519; RSA up to 4096 bits; PEM and DER keys and certificates, read from memory or from files.
- **Ascon:** Ascon-AEAD128 and Ascon-Hash256, the low-size implementation.
- **Threads:** thread-safe, through pthreads: one `mbedtls_ssl_context` per thread, sharing a config and certificates.

Not included: Ed25519 (mbedTLS 4.3 has none), DTLS, TLS 1.0 and 1.1, and old ciphers (CBC suites, 3DES, RC4, MD5).

## Licenses

Mbed TLS is used under the Apache License 2.0 and ascon-c is CC0 (public domain); their texts are in `sdk/vendor/mbedtls/LICENSE` and `sdk/vendor/ascon/LICENSE`. A program that links `dino_crypto` contains Mbed TLS, and the Apache License asks you to pass its text on with the program, for example next to it or in its own third-party notices.
