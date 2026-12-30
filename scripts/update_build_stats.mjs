import { createHash } from "node:crypto"
import { readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import assert from "node:assert/strict"

const [dir, path = "docs/index.html"] = process.argv.slice(2)
const read = name => readFileSync(join(dir, name))
const { version, installer = `bloodslides-${version}-macos-arm64.dmg`, notarized, bundleBytes, binaryBytes, libraries: libs, dmgBytes, sha256 } =
  JSON.parse(read("build-stats.json"))
assert.equal(typeof notarized, "boolean")
assert.match(version, /^\d+\.\d+\.\d+$/)
for (const n of [bundleBytes, binaryBytes, libs, dmgBytes]) {
  assert(Number.isSafeInteger(n) && n > 0, "Invalid release measurement")
}
assert(bundleBytes >= binaryBytes)
const release = JSON.parse(read("latest.json"))
const tag = "v" + version
assert.equal(release.tag_name, tag)
assert(!release.draft && !release.prerelease)
assert(installer === `bloodslides-${version}-macos-arm64.dmg` || installer === "bloodslides-macos-arm64.dmg")
const archive = read(installer)
assert.equal(archive.length, dmgBytes)
assert.equal(createHash("sha256").update(archive).digest("hex"), sha256)
const root = "https://github.com/tanmay-e-patil/bloodslides/releases"
const download = root + "/download/" + tag + "/" + installer
const feed = read("appcast.xml").toString()
assert(feed.includes("<sparkle:version>" + version + "</sparkle:version>"))
assert(feed.includes('url="' + download + '"') && feed.includes('length="' + dmgBytes + '"'))
assert(feed.includes("sparkle:edSignature=") && feed.includes("sparkle-signatures:"))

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
html = html.replace(/\n        <p class="meta" data-signing>.*?<\/p>/, "")
if (!notarized) {
  replace(/(<nav class="alt-downloads"[^>]*>[\s\S]*?<\/nav>)/,
    '\n        <p class="meta" data-signing>Apple has not notarized this build. <a href="' +
    root + '/tag/' + tag + '">Read the installation instructions</a> before opening it.</p>')
}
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
