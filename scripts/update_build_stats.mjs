import { createHash } from "node:crypto"
import { readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import assert from "node:assert/strict"

const [dir, path = "docs/index.html"] = process.argv.slice(2)
const read = name => readFileSync(join(dir, name))
const { version, installer, bundleBytes, binaryBytes, libraries: libs, dmgBytes, sha256, updateBytes, updateSha256 } =
  JSON.parse(read("build-stats.json"))
assert.match(version, /^\d+\.\d+\.\d+$/)
for (const n of [bundleBytes, binaryBytes, libs, dmgBytes, updateBytes]) {
  assert(Number.isSafeInteger(n) && n > 0, "Invalid release measurement")
}
assert(bundleBytes >= binaryBytes)
const release = JSON.parse(read("latest.json"))
const tag = "v" + version
assert.equal(release.tag_name, tag)
assert(!release.draft && !release.prerelease)
assert.equal(installer, `bloodslides-${version}-macos-arm64.dmg`)
const update = "bloodslides-update.zip"
function verify(name, size, hash) {
  const asset = release.assets.find(a => a.name === name)
  assert(asset, "Missing asset " + name)
  assert.match(hash, /^[a-f0-9]{64}$/)
  assert.equal(asset.size, size, name + " size mismatch")
  assert.equal(asset.digest, "sha256:" + hash, name + " digest mismatch")
}
for (const name of ["appcast.xml", "build-stats.json"]) {
  const data = read(name)
  verify(name, data.length, createHash("sha256").update(data).digest("hex"))
}
verify(installer, dmgBytes, sha256)
verify(update, updateBytes, updateSha256)
const root = "https://github.com/tanmay-e-patil/bloodslides/releases"
const download = root + "/download/" + tag + "/" + installer
const feed = read("appcast.xml").toString()
assert(feed.includes("<sparkle:version>" + version + "</sparkle:version>"))
const enclosures = feed.match(/<enclosure\b[^>]*>/g)
assert.equal(enclosures?.length, 1)
assert(enclosures[0].includes(`url="${root}/download/${tag}/${update}"`))
assert(enclosures[0].includes(`length="${updateBytes}"`))
assert(enclosures[0].includes("sparkle:edSignature=") && feed.includes("sparkle-signatures:"))

const mb = n => (n / 1e6).toFixed(2)
const sizes = { bundle: mb(bundleBytes), binary: mb(binaryBytes), dmg: mb(dmgBytes) }
const labels = { version, libs, dmgShort: (dmgBytes / 1e6).toFixed(1), ...sizes }
let html = readFileSync(path, "utf8")

function replace(pattern, value) {
  if (!pattern.test(html)) throw new Error(`Missing build stat: ${pattern}`)
  html = html.replace(pattern, (_, prefix) => prefix + value)
}

// Keep the installer and notes pinned to the same version as the chart.
replace(/(<a class="btn" href=")[^"]+"/g, download + '"')
if (!html.includes('data-release-notes')) {
  replace(/(<nav class="alt-downloads"[^>]*>)/, '\n          <a data-release-notes href="">Release notes</a>')
}
replace(/(<a data-release-notes href=")[^"]*"/, root + '/tag/' + tag + '"')

for (const [key, value] of Object.entries(labels)) {
  const unit = key === "version" || key === "libs" ? "" : "&nbsp;MB"
  replace(new RegExp(`(data-n="${key}"[^>]*>)[^<]*`, "g"), value + unit)
}

// Four equal intervals with enough room for the largest measured file.
const step = Math.max(0.5, Math.ceil(Math.max(...Object.values(sizes)) / 2) / 2)
replace(/(--scale: )[\d.]+/, step * 4)
for (const [key, value] of Object.entries(sizes)) {
  replace(new RegExp(`(data-bar="${key}" style="--mb: )[0-9.]+`), value)
}
const ticks = Array.from({ length: 5 }, (_, i) => `<span>${i * step}</span>`).join("")
replace(/(<div class="chart-axis" aria-hidden="true">\s*)[^\n]+/, ticks)

// Keep SoftwareApplication JSON-LD metadata aligned with the published release.
replace(/("softwareVersion": ")[^"]+"/, version + '"')
replace(/("fileSize": ")[^"]+"/, sizes.dmg + 'MB"')
replace(/("downloadUrl": ")[^"]+"/, download + '"')
replace(/("releaseNotes": ")[^"]+"/, root + '/tag/' + tag + '"')

writeFileSync(path, html)
