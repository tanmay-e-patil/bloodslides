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

# 3. Rebuild Blood WASM demo engine if present
if [ -f scripts/build_web.sh ]; then
    sh scripts/build_web.sh
fi

# 4. Measure release footprint (decimal MB)
signed_bin=bloodslides.app/Contents/MacOS/bloodslides
bin_bytes=$(stat -f "%z" "$signed_bin")
dmg_bytes=$(stat -f "%z" "$DMG_PATH")
app_bytes=$(find bloodslides.app -type f -exec stat -f "%z" {} + | awk '{s+=$1} END {print s}')
libs_count=$(otool -L "$signed_bin" | tail -n +2 | wc -l | tr -d ' ')

bundle_mb=$(awk -v b="$app_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
binary_mb=$(awk -v b="$bin_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
dmg_mb=$(awk -v b="$dmg_bytes" 'BEGIN { printf "%.2f", b / 1000000 }')
dmg_short=$(awk -v b="$dmg_bytes" 'BEGIN { printf "%.1f", b / 1000000 }')

# 5. Keep docs/metrics.js and docs/index.html static fallback numbers in sync
if [ -f docs/metrics.js ] && command -v node >/dev/null 2>&1; then
    node - "$VERSION" "$bundle_mb" "$binary_mb" "$dmg_mb" "$dmg_short" "$libs_count" <<'NODE'
const fs = require("fs");
const [version, bundleMb, binaryMb, dmgMb, dmgShort, libs] = process.argv.slice(2);

let m = fs.readFileSync("docs/metrics.js", "utf8");
m = m.replace(/version:\s*"[^"]*"/, `version: "${version}"`);
m = m.replace(/(bundle:\s*\{\s*value:\s*)[0-9.]+/, `$1${bundleMb}`);
m = m.replace(/(binary:\s*\{\s*value:\s*)[0-9.]+/, `$1${binaryMb}`);
m = m.replace(/(dmg:\s*\{\s*value:\s*)[0-9.]+/, `$1${dmgMb}`);
m = m.replace(/(dmgShort:\s*\{\s*value:\s*)[0-9.]+/, `$1${dmgShort}`);
m = m.replace(/(libs:\s*\{\s*value:\s*)[0-9]+/, `$1${libs}`);
fs.writeFileSync("docs/metrics.js", m);

if (fs.existsSync("docs/index.html")) {
  let h = fs.readFileSync("docs/index.html", "utf8");
  const replaceAttr = (key, val) => {
    const re = new RegExp(`(data-n="${key}"[^>]*>)[^<]*(<)`, "g");
    h = h.replace(re, `$1${val}$2`);
  };
  replaceAttr("version", version);
  replaceAttr("bundle", `${bundleMb}&nbsp;MB`);
  replaceAttr("binary", `${binaryMb}&nbsp;MB`);
  replaceAttr("dmg", `${dmgMb}&nbsp;MB`);
  replaceAttr("dmgShort", `${dmgShort}&nbsp;MB`);
  replaceAttr("libs", libs);
  fs.writeFileSync("docs/index.html", h);
}
NODE
fi

echo "Built $DMG_PATH (version=$VERSION, app=${bundle_mb} MB, binary=${binary_mb} MB, dmg=${dmg_mb} MB, libs=${libs_count})"
