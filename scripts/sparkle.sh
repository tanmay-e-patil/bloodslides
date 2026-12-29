#!/bin/sh
set -eu
version=2.11.1
cache="$HOME/Library/Caches/bloodslides"
dest="$cache/Sparkle-$version"
if [ ! -f "$dest/.ready" ]; then
    mkdir -p "$cache"
    tmp=$(mktemp -d "$cache/sparkle.XXXXXX")
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$tmp/archive"
    echo "d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98  $tmp/archive" | shasum -a 256 -c - >&2
    mkdir "$tmp/sdk"
    tar -xf "$tmp/archive" -C "$tmp/sdk"
    touch "$tmp/sdk/.ready"
    mv "$tmp/sdk" "$dest"
fi
echo "$dest"
