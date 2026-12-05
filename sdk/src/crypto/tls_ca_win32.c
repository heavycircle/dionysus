#include <mbedtls/x509_crt.h>

#include <windows.h>
#include <wincrypt.h>

#include <dino/core/error.h>
#include <dino/util/tls.h>

#include "../core/error_internal.h"

int dino_tls_load_system_ca(struct mbedtls_x509_crt *chain)
{
    HCERTSTORE store = CertOpenSystemStoreW(0, L"ROOT");
    int        added = 0;
    if (store)
    {
        PCCERT_CONTEXT cert = NULL;
        while ((cert = CertEnumCertificatesInStore(store, cert)) != NULL)
            if (cert->dwCertEncodingType == X509_ASN_ENCODING
                && mbedtls_x509_crt_parse_der(chain, cert->pbCertEncoded, cert->cbCertEncoded) == 0)
                added++;
        CertCloseStore(store, 0);
    }
    if (added > 0)
        return added;
    dino__error_set(DINO_ENOENT);
    return -1;
}
