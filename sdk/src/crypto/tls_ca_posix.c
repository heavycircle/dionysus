#include <mbedtls/x509_crt.h>
#include <stdlib.h>
#ifdef __APPLE__
#include <unistd.h>
#endif

#include <dino/core/error.h>
#include <dino/util/tls.h>

#include "../core/error_internal.h"

// Where distributions keep the bundle: Debian, Ubuntu, Alpine and Arch; Fedora
// and RHEL; openSUSE; Alpine's and the BSDs' other name.
static const char *const bundles[] = {
    "/etc/ssl/certs/ca-certificates.crt",
    "/etc/pki/tls/certs/ca-bundle.crt",
    "/etc/ssl/ca-bundle.pem",
    "/etc/ssl/cert.pem",
};

static int count(const mbedtls_x509_crt *chain)
{
    int n = 0;
    for (; chain && chain->raw.p; chain = chain->next)
        n++;
    return n;
}

int dino_tls_load_system_ca(struct mbedtls_x509_crt *chain)
{
    int before = count(chain);
    // OpenSSL's override, ignored in a setuid or setcap program, as OpenSSL
    // does, so the caller's environment can't pick its trust roots.
#ifdef __APPLE__
    const char *env = issetugid() ? NULL : getenv("SSL_CERT_FILE");
#else
    const char *env = secure_getenv("SSL_CERT_FILE");
#endif
    if (env && *env)
        mbedtls_x509_crt_parse_file(chain, env);
    else
        for (size_t i = 0; i < sizeof(bundles) / sizeof(bundles[0]) && count(chain) == before; i++)
            mbedtls_x509_crt_parse_file(chain, bundles[i]);
    // A positive result means some certificates were skipped, not that all failed.
    int added = count(chain) - before;
    if (added > 0)
        return added;
    dino__error_set(DINO_ENOENT);
    return -1;
}
