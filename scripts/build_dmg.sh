#!/bin/sh
set -eu

VERSION="${VERSION:-0.1.0}"
DMG_NAME="bloodslides-macos-arm64.dmg"
DMG_PATH="dist/${DMG_NAME}"

# 1. Build signed bloodslides.app
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
STAGE_DIR="$build_dir" VERSION="$VERSION" sh scripts/build_app.sh

# 2. Package drag-to-Applications DMG
mkdir -p dist
stage_dir="$build_dir/image"
mkdir "$stage_dir"
mv "$build_dir/bloodslides.app" "$stage_dir/"
if [ "${WITH_UPDATER:-0}" = 1 ]; then
    sh scripts/embed_updater.sh "$stage_dir/bloodslides.app"
fi
ln -s /Applications "$stage_dir/Applications"

rm -f "$DMG_PATH"
hdiutil create \
    -volname "bloodslides" \
    -srcfolder "$stage_dir" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

if [ "${WITH_UPDATER:-0}" = 1 ] && [ "$SIGN_ID" != "-" ]; then
    codesign --force --timestamp --sign "$SIGN_ID" "$DMG_PATH"
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
fi

# 3. Measure release footprint (decimal MB)
signed_bin="$stage_dir/bloodslides.app/Contents/MacOS/bloodslides"
bin_bytes=$(stat -f "%z" "$signed_bin")
dmg_bytes=$(stat -f "%z" "$DMG_PATH")
app_bytes=$(find "$stage_dir/bloodslides.app" -type f -exec stat -f "%z" {} + | awk '{s+=$1} END {print s}')
libs_count=$(otool -L "$signed_bin" | tail -n +2 | wc -l | tr -d ' ')

bundle_mb=$(awk -v b="$app_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
binary_mb=$(awk -v b="$bin_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
dmg_mb=$(awk -v b="$dmg_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')

# Keep measurements with the exact artifacts, including for draft releases.
if [ "${WITH_UPDATER:-0}" = 1 ]; then
    node scripts/release_stats.mjs "$VERSION" "$app_bytes" "$bin_bytes" "$libs_count"
fi

echo "Built $DMG_PATH (version=$VERSION, app=${bundle_mb} MB, binary=${binary_mb} MB, dmg=${dmg_mb} MB, libs=${libs_count})"
