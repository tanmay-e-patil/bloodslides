// Package the Sparkle update directly from the verified installer.
import assert from "node:assert/strict"
import { execFileSync, spawnSync } from "node:child_process"
import { createHash } from "node:crypto"
import { mkdtempSync, readFileSync, rmdirSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"

const [dir, expectedVersion] = process.argv.slice(2)
assert.match(expectedVersion, /^\d+\.\d+\.\d+$/)
const installer = `bloodslides-${expectedVersion}-macos-arm64.dmg`
const dmg = join(dir, installer)
const update = join(dir, "bloodslides-update.zip")
const run = (cmd, ...args) => execFileSync(cmd, args, { encoding: "utf8" }).trim()
const digest = data => createHash("sha256").update(data).digest("hex")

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
  assert.equal(version, expectedVersion)
  assert.equal(field("CFBundleVersion"), version)
  run("codesign", "--verify", "--deep", "--strict", app)
  const signature = spawnSync("codesign", ["-dv", app], { encoding: "utf8" })
  assert.equal(signature.status, 0)
  const notarized = !signature.stderr.includes("Signature=adhoc")
  if (process.env.SIGN_ID !== "-") assert(notarized, "Expected a signed release")
  if (notarized) {
    run("codesign", "--verify", "--strict", dmg)
    run("xcrun", "stapler", "validate", dmg)
  }
  const bundleBytes = run("find", app, "-type", "f", "-exec", "stat", "-f", "%z", "{}", "+")
    .split("\n").reduce((sum, size) => sum + Number(size), 0)
  const binaryBytes = Number(run("stat", "-f", "%z", binary))
  const libraries = run("otool", "-L", binary).split("\n").length - 1
  run("ditto", "-c", "-k", "--keepParent", app, update)
  const archive = readFileSync(dmg)
  const zip = readFileSync(update)
  const stats = {
    version, installer, notarized, bundleBytes, binaryBytes, libraries,
    dmgBytes: archive.length, sha256: digest(archive),
    updateBytes: zip.length, updateSha256: digest(zip)
  }
  writeFileSync(join(dir, "build-stats.json"), JSON.stringify(stats, null, 2) + "\n")
} finally {
  if (mounted) run("hdiutil", "detach", mount)
  rmdirSync(mount)
}
