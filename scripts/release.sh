#!/bin/sh
set -eu

# Build bloodslides-macos-arm64.dmg, sync docs/ metrics, and publish to GitHub Releases.
# Usage:
#   VERSION=0.1.0 sh scripts/release.sh
#   VERSION=0.2.0 sh scripts/release.sh --draft

VERSION="${VERSION:-0.1.0}"
TAG="v${VERSION}"
DMG_PATH="dist/bloodslides-macos-arm64.dmg"

VERSION="$VERSION" sh scripts/build_dmg.sh

if ! command -v gh >/dev/null 2>&1; then
    echo "error: gh CLI not found; install GitHub CLI or upload $DMG_PATH manually to release $TAG" >&2
    exit 1
fi

if gh release view "$TAG" >/dev/null 2>&1; then
    gh release upload "$TAG" "$DMG_PATH" --clobber
    echo "Updated asset on existing release $TAG"
else
    gh release create "$TAG" "$DMG_PATH" \
        --title "bloodslides ${VERSION}" \
        --generate-notes \
        "$@"
    echo "Created release $TAG with $DMG_PATH"
fi

echo "Stable download URL:"
echo "  https://github.com/tanmay-e-patil/bloodslides/releases/latest/download/bloodslides-macos-arm64.dmg"
