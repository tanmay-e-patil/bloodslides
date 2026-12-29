import { createHash } from "node:crypto"
import { readFileSync, writeFileSync } from "node:fs"

const [version, bundle, binary, libs] = process.argv.slice(2)
const dmg = readFileSync("dist/bloodslides-macos-arm64.dmg")
writeFileSync("dist/build-stats.json", JSON.stringify({
  version, notarized: process.env.SIGN_ID !== "-", bundleBytes: Number(bundle), binaryBytes: Number(binary), libraries: Number(libs),
  dmgBytes: dmg.length, sha256: createHash("sha256").update(dmg).digest("hex"),
}, null, 2) + "\n")
