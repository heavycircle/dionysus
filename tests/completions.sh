#!/usr/bin/env bash
# Checks what the completion scripts of `dino completions` offer, in each
# shell that is installed (bash always; fish and zsh when present, or when
# DINO_REQUIRE_SHELLS=1, as in CI). Needs the dino from `zig build`:
#
#   zig build && tests/completions.sh
# The complete_ functions are called by name, and the snippets in single
# quotes are other shells' code.
# shellcheck disable=SC2317,SC2016
set -uo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
dino=$repo/zig-out/bin/dino
[[ -x $dino ]] || {
    echo "tests/completions.sh: no zig-out/bin/dino; run \`zig build\` first" >&2
    exit 1
}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for shell in bash fish zsh; do "$dino" completions "$shell" >"$work/$shell"; done

# A folder to complete in: sources, a test, other files and a subfolder.
mkdir -p "$work/day/sub"
touch "$work/day/main.c" "$work/day/main_test.c" "$work/day/util.cpp" "$work/day/notes.txt" "$work/day/input.txt"
cd "$work/day" || exit 1

# What each shell offers for a command line; the last word is the one
# being completed (empty for a new word). One candidate per line, sorted.
complete_bash() {
    bash -c 'source "$1"; shift; COMP_WORDS=("$@"); COMP_CWORD=$(($# - 1)); _dino 2>/dev/null; printf "%s\n" "${COMPREPLY[@]}"' _ "$work/bash" "$@" | sed '/^$/d' | sort
}
complete_fish() {
    local line="$*"
    fish -c 'source $argv[1]; complete -C $argv[2]' "$work/fish" "$line" | cut -f1 | sort
}
# zsh completes only inside its line editor, so the helpers the script
# calls print what they would offer.
complete_zsh() {
    zsh -c '
        _describe() { local a; for a in ${(P)4}; do print -r -- ${a%%:*}; done }
        _files() { print -r -- "_files${*// /}"; }
        compadd() { shift; print -rl -- "$@"; }
        words=("${@:2}"); CURRENT=$#words; PREFIX=$words[CURRENT]
        source $1' _ "$work/zsh" "$@" | grep -- "^${*: -1}\|^_files" | sort
}

failed=0
# expect <shell> "<expected candidates, space-separated>" <words...>
expect() {
    local shell=$1 want got
    want=$(tr ' ' '\n' <<<"$2" | sed '/^$/d' | sort)
    shift 2
    got=$("complete_$shell" "$@")
    if [[ $got != "$want" ]]; then
        printf '%s: dino %s\n    want: %s\n    got:  %s\n' "$shell" "${*:2}" "${want//$'\n'/ }" "${got//$'\n'/ }"
        failed=1
    fi
}

commands='init build run test targets doctor clean cache cc c++ completions update version help'
targets='arm arm64 i386 macos-arm64 macos-x86_64 mips mips64 mips64el mipsel ppc ppc64 ppc64le win32 win64 x86_64 aarch64 amd64 i686'

# bash: command names, options, values, targets with sources, nothing after --.
expect bash "$commands" dino ''
expect bash 'build' dino bu
expect bash '--all' dino build --a
expect bash '--jobs' dino test --jo
expect bash 'arm arm64' dino build ar
expect bash "$targets main.c main_test.c sub util.cpp" dino build ''
expect bash 'main.c main_test.c' dino run main
expect bash 'sub' dino build -C s
expect bash '' dino build -j ''
expect bash '' dino run x86_64 -- ''
expect bash 'arm arm64' dino cc -target ar
expect bash 'clean' dino cache ''
expect bash 'bash' dino completions b
expect bash 'c++ cache cc clean completions' dino help c
expect bash '--no-project --no-configure' dino init --no-
expect bash '--library' dino init --l
expect bash '--check' dino update --ch

bad_shells=0
for shell in fish zsh; do
    if ! command -v "$shell" >/dev/null; then
        echo "$shell: not installed, skipped"
        [[ ${DINO_REQUIRE_SHELLS:-} == 1 ]] && bad_shells=1
        continue
    fi
    "$shell" -n "$work/$shell" || failed=1
    expect "$shell" "$commands" dino ''
    expect "$shell" 'build' dino bu
    expect "$shell" 'arm arm64' dino cc -target ar
    expect "$shell" 'clean' dino cache ''
    expect "$shell" 'c++ cache cc clean completions' dino help c
done

# fish completes options, folders and sources itself, from what the script
# declares.
if command -v fish >/dev/null; then
    expect fish 'arm arm64' dino build ar
    expect fish '--all' dino build --al
    expect fish '--jobs' dino test --jo
    expect fish 'sub/' dino build -C s
    expect fish 'main.c main_test.c' dino run main
    expect fish "$targets main.c main_test.c sub/ util.cpp" dino build ''
    expect fish '' dino run x86_64 -- ''
    expect fish '--no-project --no-configure' dino init --no-
fi

# zsh's file completion is its own; the script asks for sources and folders.
if command -v zsh >/dev/null; then
    expect zsh '--all' dino build --a
    expect zsh '--jobs' dino test --jo
    expect zsh 'arm arm64 _files-g*.(c|cc|cpp|cxx)' dino build ar
    expect zsh '_files-/' dino build -C s
    expect zsh '_files-g*.(c|cc|cpp|cxx)' dino run main
    expect zsh '' dino run x86_64 -- ''
    expect zsh '--no-project --no-configure' dino init --no-
fi

((bad_shells == 0)) || { echo "DINO_REQUIRE_SHELLS=1, but fish or zsh is missing"; failed=1; }
((failed == 0)) && echo "completions: ok"
exit $failed
