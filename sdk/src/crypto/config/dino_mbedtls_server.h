// Added to dino_mbedtls_config.h, through MBEDTLS_USER_CONFIG_FILE, for a
// dino_crypto(<name> SERVER) build: TLS server support too. Only the SDK's
// own tests use one so far.
#define MBEDTLS_SSL_SRV_C
