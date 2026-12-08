// The crypto half of the mbedTLS configuration dino_crypto is built with
// (docs/sdk/tls.md), through TF_PSA_CRYPTO_CONFIG_FILE: what TLS needs, plus
// the primitives programs use with OpenSSL peers. A program links only the
// parts it calls.
#ifndef DINO_CRYPTO_CONFIG_H
#define DINO_CRYPTO_CONFIG_H

// AEAD, hashes, MACs and key derivation.
#define PSA_WANT_ALG_GCM               1
#define PSA_WANT_ALG_CHACHA20_POLY1305 1
#define PSA_WANT_ALG_SHA_1             1 // to parse SHA-1-signed roots; not trusted below them
#define PSA_WANT_ALG_SHA_256           1
#define PSA_WANT_ALG_SHA_384           1
#define PSA_WANT_ALG_SHA_512           1
#define PSA_WANT_ALG_HMAC              1
#define PSA_WANT_ALG_HKDF              1
#define PSA_WANT_ALG_HKDF_EXTRACT      1
#define PSA_WANT_ALG_HKDF_EXPAND       1
#define PSA_WANT_ALG_TLS12_PRF         1
#define PSA_WANT_ALG_TLS12_PSK_TO_MS   1
#define PSA_WANT_KEY_TYPE_AES          1
#define PSA_WANT_KEY_TYPE_CHACHA20     1
#define PSA_WANT_KEY_TYPE_DERIVE       1
#define PSA_WANT_KEY_TYPE_HMAC         1

// Key agreement and signatures: X25519, P-256, P-384 and P-521, RSA.
#define PSA_WANT_ALG_ECDH                       1
#define PSA_WANT_ALG_ECDSA                      1
#define PSA_WANT_ALG_DETERMINISTIC_ECDSA        1
#define PSA_WANT_ALG_RSA_PKCS1V15_SIGN          1
#define PSA_WANT_ALG_RSA_PSS                    1
#define PSA_WANT_ECC_MONTGOMERY_255             1
#define PSA_WANT_ECC_SECP_R1_256                1
#define PSA_WANT_ECC_SECP_R1_384                1
#define PSA_WANT_ECC_SECP_R1_521                1
#define PSA_WANT_KEY_TYPE_ECC_PUBLIC_KEY        1
#define PSA_WANT_KEY_TYPE_ECC_KEY_PAIR_BASIC    1
#define PSA_WANT_KEY_TYPE_ECC_KEY_PAIR_IMPORT   1
#define PSA_WANT_KEY_TYPE_ECC_KEY_PAIR_EXPORT   1
#define PSA_WANT_KEY_TYPE_ECC_KEY_PAIR_GENERATE 1
#define PSA_WANT_KEY_TYPE_RSA_PUBLIC_KEY        1
#define PSA_WANT_KEY_TYPE_RSA_KEY_PAIR_BASIC    1
#define PSA_WANT_KEY_TYPE_RSA_KEY_PAIR_IMPORT   1
#define MBEDTLS_MPI_MAX_SIZE                    512 // RSA keys up to 4096 bits
#define MBEDTLS_ECP_NIST_OPTIM

// Keys and certificates as PEM or DER, from memory or files.
#define MBEDTLS_PK_C
#define MBEDTLS_PK_PARSE_C
#define MBEDTLS_PK_WRITE_C
#define MBEDTLS_ASN1_PARSE_C
#define MBEDTLS_ASN1_WRITE_C
#define MBEDTLS_BASE64_C
#define MBEDTLS_PEM_PARSE_C
#define MBEDTLS_PEM_WRITE_C
#define MBEDTLS_FS_IO

// The PSA core, with randomness from the OS (getrandom or /dev/urandom,
// BCryptGenRandom), certificate dates from the clock, and locks so threads can
// share it.
#define MBEDTLS_PSA_CRYPTO_C
#define MBEDTLS_PSA_BUILTIN_GET_ENTROPY
#define MBEDTLS_CTR_DRBG_C
#define MBEDTLS_PLATFORM_C
#define MBEDTLS_HAVE_TIME
#define MBEDTLS_HAVE_TIME_DATE
#define MBEDTLS_THREADING_C
#define MBEDTLS_THREADING_PTHREAD

#endif
