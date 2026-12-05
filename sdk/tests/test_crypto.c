// dino_crypto as shipped: the system CA store, a few PSA primitives, and
// Ascon against NIST SP 800-232's known answers.
#include <mbedtls/x509_crt.h>
#include <psa/crypto.h>
#include <stdio.h>
#include <string.h>
#include <utest.h>

#include <dino/util/ascon.h>
#include <dino/util/tls.h>

UTEST(crypto, loads_the_system_ca_store)
{
    ASSERT_EQ(PSA_SUCCESS, psa_crypto_init());
    mbedtls_x509_crt chain;
    mbedtls_x509_crt_init(&chain);
    int n = dino_tls_load_system_ca(&chain);
    EXPECT_GT(n, 10);
    // Adding again counts only what this call added.
    EXPECT_EQ(n, dino_tls_load_system_ca(&chain));
    mbedtls_x509_crt_free(&chain);
    mbedtls_psa_crypto_free();
}

// SHA-256("abc") from FIPS 180-2, and an AES-128-GCM round trip.
UTEST(crypto, psa_primitives)
{
    ASSERT_EQ(PSA_SUCCESS, psa_crypto_init());
    static const uint8_t abc[32] = { 0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea, 0x41, 0x41,
        0x40, 0xde, 0x5d, 0xae, 0x22, 0x23, 0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c, 0xb4,
        0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad };
    uint8_t              digest[32];
    size_t               len;
    EXPECT_EQ(PSA_SUCCESS,
        psa_hash_compute(PSA_ALG_SHA_256, (const uint8_t *)"abc", 3, digest, sizeof(digest), &len));
    EXPECT_EQ(0, memcmp(abc, digest, 32));

    psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
    psa_set_key_type(&a, PSA_KEY_TYPE_AES);
    psa_set_key_bits(&a, 128);
    psa_set_key_algorithm(&a, PSA_ALG_GCM);
    psa_set_key_usage_flags(&a, PSA_KEY_USAGE_ENCRYPT | PSA_KEY_USAGE_DECRYPT);
    psa_key_id_t key;
    ASSERT_EQ(PSA_SUCCESS, psa_generate_key(&a, &key));
    uint8_t nonce[12] = { 0 }, sealed[32], opened[32];
    size_t  slen, olen;
    EXPECT_EQ(PSA_SUCCESS,
        psa_aead_encrypt(key, PSA_ALG_GCM, nonce, 12, NULL, 0, (const uint8_t *)"hello", 5, sealed,
            sizeof(sealed), &slen));
    sealed[0] ^= 1;
    EXPECT_NE(PSA_SUCCESS,
        psa_aead_decrypt(
            key, PSA_ALG_GCM, nonce, 12, NULL, 0, sealed, slen, opened, sizeof(opened), &olen));
    sealed[0] ^= 1;
    EXPECT_EQ(PSA_SUCCESS,
        psa_aead_decrypt(
            key, PSA_ALG_GCM, nonce, 12, NULL, 0, sealed, slen, opened, sizeof(opened), &olen));
    EXPECT_EQ(0, memcmp("hello", opened, 5));
    psa_destroy_key(key);
    mbedtls_psa_crypto_free();
}

// Hex to bytes, for the known-answer vectors below.
static size_t unhex(uint8_t *out, const char *hex)
{
    size_t n = 0;
    for (; hex[0] && hex[1]; hex += 2)
    {
        unsigned v;
        sscanf(hex, "%2x", &v);
        out[n++] = (uint8_t)v;
    }
    return n;
}

// From ascon-c's LWC_AEAD_KAT_128_128.txt: counts 1, 2, 34 and 545.
UTEST(crypto, ascon_aead_known_answers)
{
    static const char *const kats[][3] = {
        { "", "", "4F9C278211BEC9316BF68F46EE8B2EC6" },
        { "", "30", "CCCB674FE18A09A285D6AB11B35675C0" },
        { "20", "", "E8DD576ABA1CD3E6FC704DE02AEDB79588" },
        { "202122232425262728292A2B2C2D2E2F", "303132333435363738393A3B3C3D3E3F",
            "6373EBB28BE97C9BAC090CF399C13EF13ABFC0D209E8F4844C90814D13F32C59" },
    };
    uint8_t key[16], nonce[16];
    unhex(key, "000102030405060708090A0B0C0D0E0F");
    unhex(nonce, "101112131415161718191A1B1C1D1E1F");
    for (size_t i = 0; i < sizeof(kats) / sizeof(kats[0]); i++)
    {
        uint8_t pt[32], ad[32], want[48], got[48], back[32];
        size_t  ptlen = unhex(pt, kats[i][0]), adlen = unhex(ad, kats[i][1]),
               ctlen = unhex(want, kats[i][2]);
        dino_ascon_encrypt(got, pt, ptlen, ad, adlen, nonce, key);
        EXPECT_EQ(0, memcmp(want, got, ctlen));
        EXPECT_EQ(0, dino_ascon_decrypt(back, got, ctlen, ad, adlen, nonce, key));
        EXPECT_EQ(0, memcmp(pt, back, ptlen));
    }
    // In place, and a changed byte refused with the output wiped.
    uint8_t msg[21] = "in place";
    dino_ascon_encrypt(msg, msg, 5, NULL, 0, nonce, key);
    EXPECT_EQ(0, dino_ascon_decrypt(msg, msg, 5 + DINO_ASCON_TAG_SIZE, NULL, 0, nonce, key));
    EXPECT_EQ(0, memcmp("in pl", msg, 5));
    dino_ascon_encrypt(msg, msg, 5, NULL, 0, nonce, key);
    msg[2] ^= 1;
    EXPECT_EQ(-1, dino_ascon_decrypt(msg, msg, 5 + DINO_ASCON_TAG_SIZE, NULL, 0, nonce, key));
    EXPECT_EQ(0, memcmp("\0\0\0\0\0", msg, 5));
    EXPECT_EQ(-1, dino_ascon_decrypt(msg, msg, DINO_ASCON_TAG_SIZE - 1, NULL, 0, nonce, key));
}

// From ascon-c's LWC_HASH_KAT_128_256.txt: counts 1, 2, 3 and 33.
UTEST(crypto, ascon_hash_known_answers)
{
    static const char *const kats[][2] = {
        { "", "0B3BE5850F2F6B98CAF29F8FDEA89B64A1FA70AA249B8F839BD53BAA304D92B2" },
        { "00", "0728621035AF3ED2BCA03BF6FDE900F9456F5330E4B5EE23E7F6A1E70291BC80" },
        { "0001", "6115E7C9C4081C2797FC8FE1BC57A836AFA1C5381E556DD583860CA2DFB48DD2" },
        { "000102030405060708090A0B0C0D0E0F101112131415161718191A1B1C1D1E1F",
            "BD9D3D60A66B53868EAB2A5C74539A518A1F60F01EB176C60E43DEE81680B33E" },
    };
    for (size_t i = 0; i < sizeof(kats) / sizeof(kats[0]); i++)
    {
        uint8_t msg[32], want[32], got[DINO_ASCON_HASH_SIZE];
        size_t  len = unhex(msg, kats[i][0]);
        unhex(want, kats[i][1]);
        dino_ascon_hash(got, msg, len);
        EXPECT_EQ(0, memcmp(want, got, 32));
    }
}

UTEST_MAIN()
