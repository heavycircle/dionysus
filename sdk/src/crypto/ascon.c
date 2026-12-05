#include <dino/util/ascon.h>

#include <string.h>

// sdk/vendor/ascon's NIST entry points, renamed when compiled (crypto.cmake)
// so they can't clash with another Ascon or NIST library in the program.
int dino__ascon_aead_encrypt(unsigned char *c, unsigned long long *clen, const unsigned char *m,
    unsigned long long mlen, const unsigned char *ad, unsigned long long adlen,
    const unsigned char *nsec, const unsigned char *npub, const unsigned char *k);
int dino__ascon_aead_decrypt(unsigned char *m, unsigned long long *mlen, unsigned char *nsec,
    const unsigned char *c, unsigned long long clen, const unsigned char *ad,
    unsigned long long adlen, const unsigned char *npub, const unsigned char *k);
int dino__ascon_hash(unsigned char *out, const unsigned char *in, unsigned long long inlen);

void dino_ascon_encrypt(uint8_t *out, const uint8_t *in, size_t len, const uint8_t *ad,
    size_t adlen, const uint8_t *nonce, const uint8_t *key)
{
    unsigned long long clen;
    dino__ascon_aead_encrypt(out, &clen, in, len, ad, adlen, NULL, nonce, key);
}

int dino_ascon_decrypt(uint8_t *out, const uint8_t *in, size_t len, const uint8_t *ad, size_t adlen,
    const uint8_t *nonce, const uint8_t *key)
{
    unsigned long long mlen;
    if (len < DINO_ASCON_TAG_SIZE)
        return -1;
    if (dino__ascon_aead_decrypt(out, &mlen, NULL, in, len, ad, adlen, nonce, key) == 0)
        return 0;
    // Upstream leaves the unauthenticated plaintext behind.
    memset(out, 0, len - DINO_ASCON_TAG_SIZE);
    return -1;
}

void dino_ascon_hash(uint8_t *out, const uint8_t *in, size_t len)
{
    dino__ascon_hash(out, in, len);
}
