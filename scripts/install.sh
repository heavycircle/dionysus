#!/bin/sh
# Install dino for this user, with no sudo:
#
#   curl -fsSL https://github.com/heavycircle/dionysus/releases/latest/download/install.sh | sh
#
# Downloads the release archive for this host, checks it against the release's
# SHA256SUMS, puts dino in ~/.local/bin, then runs `dino update` for the Zig it
# builds with. Later updates are `dino update`.
#
#   DINO_VERSION       a release to install, e.g. 1.7.0, or nightly (default: the newest)
#   DINO_INSTALL_DIR   where dino goes (default: ~/.local/bin)
#   DINO_UPDATE_URL    releases laid out like GitHub's, as `dino update` reads
set -eu

# All in one function, run on the last line: a download cut short runs nothing.
main() {
    case $(uname -s) in
    Linux) os=linux ;;
    Darwin) os=macos ;;
    *) die "no installer for $(uname -s): download the archive from https://github.com/heavycircle/dionysus/releases" ;;
    esac
    case $(uname -m) in
    x86_64 | amd64) arch=x86_64 ;;
    aarch64 | arm64) arch=aarch64 ;;
    *) die "no release archive for $(uname -m)" ;;
    esac

    base=${DINO_UPDATE_URL:-https://github.com/heavycircle/dionysus/releases}
    base=${base%/}
    case ${DINO_VERSION:-latest} in
    latest | stable) url=$base/latest/download ;;
    nightly) url=$base/download/nightly ;;
    *) url=$base/download/v${DINO_VERSION#v} ;;
    esac
    bin=${DINO_INSTALL_DIR:-$HOME/.local/bin}

    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    fetch "$url/SHA256SUMS" "$tmp/SHA256SUMS"
    line=$(grep -E "^[0-9a-f]{64} [ *]dino-[^ ]*-$arch-$os\.tar\.xz\$" "$tmp/SHA256SUMS" | head -n 1)
    [ -n "$line" ] || die "$url/SHA256SUMS lists no dino for $arch-$os"
    sum=${line%% *}
    name=${line##*[ *]}
    fetch "$url/$name" "$tmp/$name"
    [ "$(sha256 "$tmp/$name")" = "$sum" ] || die "$name doesn't match its SHA256SUMS entry: not installing it"

    tar -xJf "$tmp/$name" -C "$tmp"
    mkdir -p "$bin"
    # Copied next to the old one and renamed over it: a running dino is never half-written.
    cp "$tmp/${name%.tar.xz}/dino" "$bin/.dino.install"
    chmod 755 "$bin/.dino.install"
    mv -f "$bin/.dino.install" "$bin/dino"
    version=$("$bin/dino" version)
    echo "installed $version to $bin/dino"

    # Its own version: fetches Zig if needed, and installs no other dino. Its
    # "installed already" would read as news; errors still reach stderr.
    echo "checking for the Zig dino builds with (a 60 MB download if it's missing)"
    "$bin/dino" update --version "${version##* }" >/dev/null ||
        die "dino couldn't fetch its Zig; run \`dino update\` once that's fixed"

    case :$PATH: in
    *:"$bin":*) ;;
    *)
        echo
        echo "$bin isn't on PATH. Add it in your shell's startup file:"
        echo "    export PATH=\"$bin:\$PATH\"   # bash (~/.bashrc), zsh (~/.zshrc)"
        echo "    fish_add_path $bin   # fish"
        ;;
    esac
    echo "Run \`dino doctor\` to check the rest of the setup."
}

die() {
    echo "install.sh: $*" >&2
    exit 1
}

fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --proto '=https,file' -o "$2" "$1" || die "downloading $1 failed"
    elif command -v wget >/dev/null 2>&1; then
        wget -qO "$2" "$1" || die "downloading $1 failed"
    else
        die "needs curl or wget"
    fi
}

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

main "$@"
