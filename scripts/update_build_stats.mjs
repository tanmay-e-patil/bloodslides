import { readFileSync, writeFileSync } from "node:fs"

const [version, bundle, binary, dmg, dmgShort, libs] = process.argv.slice(2)
const sizes = { bundle, binary, dmg }
const labels = { version, libs, dmgShort, ...sizes }
const path = "docs/index.html"
let html = readFileSync(path, "utf8")

function replace(pattern, value) {
  if (!pattern.test(html)) throw new Error(`Missing build stat: ${pattern}`)
  html = html.replace(pattern, (_, prefix) => prefix + value)
}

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
writeFileSync(path, html)
