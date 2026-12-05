#!/usr/bin/env bash
# Refreshes sdk/vendor/mbedtls and sdk/vendor/ascon, the sources of the
# dino_crypto library (docs/sdk/tls.md), from pinned upstream releases. To
# update, change a version and its checksum below, run this, and build and
# test (CONTRIBUTING.md#vendored-crypto):
#
#   scripts/vendor-crypto.sh
set -euo pipefail

# The release archive and the SHA-256 in its release notes.
mbedtls_version=4.3.0
mbedtls_sha256=1c87cba094cb40f097ebe0eba440a74939b71dab4e1d0d566bc90749ff381d18
# ascon-c has no release with the NIST SP 800-232 algorithms yet, so a commit.
ascon_commit=446347f21b209f3921c65ece70027c366cbe1693
ascon_sha256=bc1110cfcd1719244f00eb127763635f921e5e404aa9f833cc475657a57e0849

repo=$(cd "$(dirname "$0")/.." && pwd)
vendor=$repo/sdk/vendor
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
    local url=$1 sha=$2 out=$work/$3
    curl -sSLf -o "$out" "$url"
    echo "$sha  $out" | sha256sum -c --quiet - || {
        echo "vendor-crypto: $url doesn't match its pinned checksum" >&2
        exit 1
    }
}

fetch "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$mbedtls_version/mbedtls-$mbedtls_version.tar.bz2" \
    "$mbedtls_sha256" mbedtls.tar.bz2
fetch "https://github.com/ascon/ascon-c/archive/$ascon_commit.tar.gz" "$ascon_sha256" ascon.tar.gz
tar xjf "$work/mbedtls.tar.bz2" -C "$work"
tar xzf "$work/ascon.tar.gz" -C "$work"

# mbedTLS: the release archive, which has the generated sources a git checkout
# lacks, without its tests, programs, docs and optional drivers. The ML-DSA
# driver's headers stay: the driver dispatch includes them whatever the config.
src=$work/mbedtls-$mbedtls_version
rm -rf "$vendor/mbedtls"
mkdir -p "$vendor/mbedtls/tf-psa-crypto/drivers/pqcp"
cp "$src/LICENSE" "$vendor/mbedtls/"
cp -r "$src/include" "$src/library" "$vendor/mbedtls/"
for dir in include core dispatch utilities platform extras drivers/builtin; do
    mkdir -p "$vendor/mbedtls/tf-psa-crypto/$dir"
    cp -r "$src/tf-psa-crypto/$dir/." "$vendor/mbedtls/tf-psa-crypto/$dir/"
done
cp -r "$src/tf-psa-crypto/drivers/pqcp/include" "$vendor/mbedtls/tf-psa-crypto/drivers/pqcp/"
find "$vendor/mbedtls" -type f ! -name '*.c' ! -name '*.h' ! -name LICENSE -delete

# Ascon: the portable low-size implementations of Ascon-AEAD128 and
# Ascon-Hash256, and the two NIST API headers they include.
src=$work/ascon-c-$ascon_commit
rm -rf "$vendor/ascon"
mkdir -p "$vendor/ascon/aead" "$vendor/ascon/hash" "$vendor/ascon/include"
cp "$src/LICENSE" "$vendor/ascon/"
cp "$src/crypto_aead/asconaead128/opt32_lowsize/"*.[ch] "$vendor/ascon/aead/"
cp "$src/crypto_hash/asconhash256/opt32_lowsize/"*.[ch] "$vendor/ascon/hash/"
cp "$src/tests/crypto_aead.h" "$src/tests/crypto_hash.h" "$vendor/ascon/include/"

cat >"$vendor/VERSIONS" <<EOF
mbedtls $mbedtls_version sha256:$mbedtls_sha256
ascon-c $ascon_commit sha256:$ascon_sha256
EOF
echo "vendor-crypto: mbedtls $mbedtls_version and ascon-c ${ascon_commit:0:12} in sdk/vendor"
