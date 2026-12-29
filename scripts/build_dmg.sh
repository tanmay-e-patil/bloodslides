#!/bin/sh
set -eu

VERSION="${VERSION:-0.1.0}"
DMG_NAME="bloodslides-macos-arm64.dmg"
DMG_PATH="dist/${DMG_NAME}"

# 1. Build signed bloodslides.app
VERSION="$VERSION" sh scripts/build_app.sh

# 2. Package drag-to-Applications DMG
mkdir -p dist
stage_dir=$(mktemp -d)
trap 'rm -rf "$stage_dir"' EXIT

cp -R bloodslides.app "$stage_dir/bloodslides.app"
ln -s /Applications "$stage_dir/Applications"

rm -f "$DMG_PATH"
hdiutil create \
    -volname "bloodslides" \
    -srcfolder "$stage_dir" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

# 3. Measure release footprint (decimal MB)
signed_bin=bloodslides.app/Contents/MacOS/bloodslides
bin_bytes=$(stat -f "%z" "$signed_bin")
dmg_bytes=$(stat -f "%z" "$DMG_PATH")
app_bytes=$(find bloodslides.app -type f -exec stat -f "%z" {} + | awk '{s+=$1} END {print s}')
libs_count=$(otool -L "$signed_bin" | tail -n +2 | wc -l | tr -d ' ')

bundle_mb=$(awk -v b="$app_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
binary_mb=$(awk -v b="$bin_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
dmg_mb=$(awk -v b="$dmg_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
dmg_short=$(awk -v b="$dmg_bytes" 'BEGIN { printf "%.1f", b / 1000000 }')

# 4. Publish the measured values directly in the static site.
if [ -f docs/index.html ] && command -v node >/dev/null 2>&1; then
    node scripts/update_build_stats.mjs "$VERSION" "$bundle_mb" "$binary_mb" "$dmg_mb" "$dmg_short" "$libs_count"
fi

echo "Built $DMG_PATH (version=$VERSION, app=${bundle_mb} MB, binary=${binary_mb} MB, dmg=${dmg_mb} MB, libs=${libs_count})"
