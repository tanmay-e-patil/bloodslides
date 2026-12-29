#!/bin/sh
# Exercise the same renderer as GitHub Actions with the local release artifacts.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp dist/appcast.xml dist/build-stats.json dist/bloodslides-macos-arm64.dmg "$tmp"
cp docs/index.html "$tmp/index.html"
version=$(node -p 'require("./dist/build-stats.json").version')
render() {
    node scripts/update_build_stats.mjs "$tmp" "$tmp/index.html"
}
reject() {
    if render 2>/dev/null; then
        echo "Unexpectedly accepted inconsistent release" >&2
        exit 1
    fi
    cmp "$tmp/index.html" "$tmp/expected"
}
echo "{\"tag_name\":\"v$version\",\"draft\":false,\"prerelease\":false}" > "$tmp/latest.json"
render
cp "$tmp/index.html" "$tmp/expected"
render
cmp "$tmp/index.html" "$tmp/expected"
node --input-type=module - "$tmp/index.html" <<'JS'
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
const html = readFileSync(process.argv[2], "utf8")
const s = JSON.parse(readFileSync("dist/build-stats.json"))
assert.equal(html.includes("data-signing"), !s.notarized)
assert.equal(html.split('data-n="version">' + s.version + '<').length, 4)
assert(html.includes('/download/v' + s.version + '/bloodslides-macos-arm64.dmg"'))
assert(html.includes('/tag/v' + s.version + '"'))
assert(html.includes('data-n="libs">' + s.libraries + '<'))
for (const key of ["bundle", "binary", "dmg"]) {
  const size = (s[key + "Bytes"] / 1e6).toFixed(2)
  assert(html.includes('data-bar="' + key + '" style="--mb: ' + size))
  assert(html.includes('data-n="' + key + '">' + size + '&nbsp;MB'))
}
JS
cp "$tmp/latest.json" "$tmp/stable"
echo '{"tag_name":"v0.0.0"}' > "$tmp/latest.json"
reject
echo "{\"tag_name\":\"v$version\",\"draft\":true}" > "$tmp/latest.json"
reject
mv "$tmp/stable" "$tmp/latest.json"
echo x >> "$tmp/bloodslides-macos-arm64.dmg"
reject
echo "Website release sync passed"
