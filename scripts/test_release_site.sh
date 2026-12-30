#!/bin/sh
# Exercise the same renderer as GitHub Actions with the local release artifacts.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp dist/appcast.xml "$tmp"
cp docs/index.html "$tmp/index.html"
version=$(xmllint --xpath 'string(//item/*[local-name()="version"])' "$tmp/appcast.xml")
installer=$(basename "$(xmllint --xpath 'string(//item/enclosure/@url)' "$tmp/appcast.xml")")
case "$installer" in
    "bloodslides-$version-macos-arm64.dmg"|bloodslides-macos-arm64.dmg) ;;
    *) exit 1 ;;
esac
cp "dist/$installer" "$tmp"
# Simulate the asset metadata supplied by GitHub for a local build.
node --input-type=module - "$tmp" "$version" "$installer" <<'JS'
import {createHash} from "node:crypto"
import {readFileSync, writeFileSync} from "node:fs"
const [, , dir, version, installer] = process.argv
const assets = ["appcast.xml", installer].map(name => ({
  name, digest: "sha256:" + createHash("sha256").update(readFileSync(dir + "/" + name)).digest("hex")
}))
writeFileSync(dir + "/latest.json", JSON.stringify({tag_name:"v" + version, draft:false, prerelease:false, assets}))
JS
node scripts/release_stats.mjs "$tmp"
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
assert.equal(html.includes("data-signing"), !s.notarized)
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
mv "$tmp/stable" "$tmp/latest.json"
echo x >> "$tmp/$installer"
reject
if node scripts/release_stats.mjs "$tmp" 2>/dev/null; then
    echo "Accepted a DMG with the wrong release digest" >&2
    exit 1
fi
echo "Website release sync passed"
