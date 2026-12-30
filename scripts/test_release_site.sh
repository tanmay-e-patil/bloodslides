#!/bin/sh
# Exercise the same renderer as GitHub Actions with the local release artifacts.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp dist/appcast.xml dist/build-stats.json "$tmp/"
cp docs/index.html "$tmp/index.html"
version=$(xmllint --xpath 'string(//item/*[local-name()="version"])' "$tmp/appcast.xml")
installer="bloodslides-$version-macos-arm64.dmg"
ditto -x -k dist/bloodslides-update.zip "$tmp/update"
app="$tmp/update/bloodslides.app"
codesign --verify --deep --strict "$app"
test "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" = "$version"

# Simulate the asset metadata supplied by GitHub for a local build.
node --input-type=module - "$tmp" "$version" "$installer" <<'JS'
import {createHash} from "node:crypto"
import {readFileSync, writeFileSync} from "node:fs"
const [, , dir, version, installer] = process.argv
const assets = ["appcast.xml", "build-stats.json", installer, "bloodslides-update.zip"].map(name => {
  const bytes = readFileSync("dist/" + name)
  return {name, size: bytes.length, digest: "sha256:" + createHash("sha256").update(bytes).digest("hex")}
})
writeFileSync(dir + "/latest.json", JSON.stringify({tag_name:"v" + version, draft:false, prerelease:false, assets}))
JS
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
render
cp "$tmp/index.html" "$tmp/expected"
render
cmp "$tmp/index.html" "$tmp/expected"
node --input-type=module - "$tmp/index.html" "$tmp/build-stats.json" <<'JS'
import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
const html = readFileSync(process.argv[2], "utf8")
const s = JSON.parse(readFileSync(process.argv[3]))
assert(!html.includes("data-signing"))
assert.equal(html.split('data-n="version">' + s.version + '<').length, 4)
const url = 'https://github.com/tanmay-e-patil/bloodslides/releases/download/v' + s.version + '/' + s.installer
const links = Array.from(html.matchAll(/<a class="btn" href="([^"]+)"/g), match => match[1])
assert.deepEqual(links, [url, url])
assert(html.includes('/tag/v' + s.version + '"'))
assert(html.includes('"softwareVersion": "' + s.version + '"'))
assert(html.includes('"fileSize": "' + (s.dmgBytes / 1e6).toFixed(2) + 'MB"'))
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
for asset in "$installer" bloodslides-update.zip appcast.xml build-stats.json; do
    node -e 'const fs = require("node:fs")
      const release = JSON.parse(fs.readFileSync(process.argv[1]))
      release.assets.find(a => a.name === process.argv[2]).digest = "sha256:" + "0".repeat(64)
      console.log(JSON.stringify(release))' "$tmp/stable" "$asset" > "$tmp/latest.json"
    reject
done
echo "Website release sync passed"
