// Measure the published installer on macOS without launching the app.
import assert from "node:assert/strict"
import { execFileSync, spawnSync } from "node:child_process"
import { createHash } from "node:crypto"
import { mkdtempSync, readFileSync, rmdirSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const dir = process.argv[2]
const release = JSON.parse(readFileSync(join(dir, "latest.json")))
assert(!release.draft && !release.prerelease)
assert.match(release.tag_name, /^v\d+\.\d+\.\d+$/)
const tagVersion = release.tag_name.slice(1)
const versioned = `bloodslides-${tagVersion}-macos-arm64.dmg`
const installer = release.assets.some(a => a.name === versioned) ? versioned : "bloodslides-macos-arm64.dmg"
const dmg = join(dir, installer)
const run = (cmd, ...args) => execFileSync(cmd, args, { encoding: "utf8" }).trim()

function verify(name) {
  const asset = release.assets.find(a => a.name === name)
  const data = readFileSync(join(dir, name))
  const sha256 = createHash("sha256").update(data).digest("hex")
  assert.equal(asset?.digest, "sha256:" + sha256, name + " differs from GitHub")
  return { dmgBytes: data.length, sha256 }
}

verify("appcast.xml")
const archive = verify(installer)
const mount = mkdtempSync(join(tmpdir(), "bloodslides-"))
let mounted = false
try {
  run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, dmg)
  mounted = true
  const app = join(mount, "bloodslides.app")
  const plist = join(app, "Contents/Info.plist")
  const binary = join(app, "Contents/MacOS/bloodslides")
  const field = key => run("plutil", "-extract", key, "raw", plist)
  assert.equal(field("CFBundleIdentifier"), "com.bloodslides.app")
  const version = field("CFBundleShortVersionString")
  assert.equal("v" + version, release.tag_name)
  run("codesign", "--verify", "--deep", "--strict", app)
  const signature = spawnSync("codesign", ["-dv", app], { encoding: "utf8" })
  assert.equal(signature.status, 0)
  const notarized = !signature.stderr.includes("Signature=adhoc")
  if (notarized) run("xcrun", "stapler", "validate", dmg)
  const bundleBytes = run("find", app, "-type", "f", "-exec", "stat", "-f", "%z", "{}", "+")
    .split("\n").reduce((sum, size) => sum + Number(size), 0)
  const binaryBytes = Number(run("stat", "-f", "%z", binary))
  const libraries = run("otool", "-L", binary).split("\n").length - 1
  const stats = { version, installer, notarized, bundleBytes, binaryBytes, libraries, ...archive }
  writeFileSync(join(dir, "build-stats.json"), JSON.stringify(stats, null, 2) + "\n")
} finally {
  if (mounted) run("hdiutil", "detach", mount)
  rmdirSync(mount)
}
