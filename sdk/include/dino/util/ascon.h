#ifndef DINO_UTIL_ASCON_H
#define DINO_UTIL_ASCON_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C"
{
#endif

// Ascon (NIST SP 800-232): a lightweight AEAD and hash. Small and fast without
// AES hardware, for links between dino programs; OpenSSL has no Ascon, so use
// AES-GCM or ChaCha20-Poly1305 (<psa/crypto.h>) with other peers. Link
// dino_crypto. Since 1.3.

#define DINO_ASCON_KEY_SIZE   16 // bytes in a key
#define DINO_ASCON_NONCE_SIZE 16 // bytes in a nonce
#define DINO_ASCON_TAG_SIZE   16 // bytes the tag adds to a message
#define DINO_ASCON_HASH_SIZE  32 // bytes in a hash

/**
 * Encrypt and authenticate with Ascon-AEAD128.
 *
 * Never use a nonce twice with the same key: that reveals the messages. A
 * random nonce (getentropy) or a counter that never repeats will do.
 *
 * @param  out    len + DINO_ASCON_TAG_SIZE bytes: the ciphertext, then the tag.
 * @param  in     The message; it may be out itself.
 * @param  len    Its length.
 * @param  ad     Data authenticated but not encrypted (a header), or NULL.
 * @param  adlen  Its length.
 * @param  nonce  DINO_ASCON_NONCE_SIZE bytes.
 * @param  key    DINO_ASCON_KEY_SIZE bytes.
 */
void dino_ascon_encrypt(uint8_t *out, const uint8_t *in, size_t len, const uint8_t *ad,
    size_t adlen, const uint8_t *nonce, const uint8_t *key);

/**
 * Check and decrypt what dino_ascon_encrypt produced.
 *
 * @param  out    len - DINO_ASCON_TAG_SIZE bytes for the message; it may be in
 *                itself. Left zeroed when the check fails.
 * @param  in     The ciphertext followed by the tag.
 * @param  len    Its length, tag included.
 * @param  ad     The same associated data as for encrypting, or NULL.
 * @param  adlen  Its length.
 * @param  nonce  The nonce it was encrypted with.
 * @param  key    The key.
 * @return 0 if it's authentic; -1 if it was changed, has another key, nonce or
 *         associated data, or is shorter than a tag.
 */
int dino_ascon_decrypt(uint8_t *out, const uint8_t *in, size_t len, const uint8_t *ad, size_t adlen,
    const uint8_t *nonce, const uint8_t *key);

/**
 * Hash with Ascon-Hash256.
 *
 * @param  out  DINO_ASCON_HASH_SIZE bytes.
 * @param  in   The data.
 * @param  len  Its length.
 */
void dino_ascon_hash(uint8_t *out, const uint8_t *in, size_t len);

#ifdef __cplusplus
}
#endif

#endif // DINO_UTIL_ASCON_H
