// Single source of truth for published bloodslides numbers and release links.
// index.html repeats these values as plain text for search engines and no-JS readers.
// Running `sh scripts/build_dmg.sh` updates both this file and index.html automatically.

export const release = {
  version: "0.1.0",
  repo: "tanmay-e-patil/bloodslides",
  assetName: "bloodslides-macos-arm64.dmg",
  downloadDmg: "https://github.com/tanmay-e-patil/bloodslides/releases/latest/download/bloodslides-macos-arm64.dmg",
}

// Measured from the arm64 release build of bloodslides on macOS 15 (decimal MB).
export const metrics = {
  bundle: { value: 2.18, unit: "MB", digits: 2 },
  binary: { value: 1.88, unit: "MB", digits: 2 },
  dmg: { value: 1.58, unit: "MB", digits: 2 },
  dmgShort: { value: 1.6, unit: "MB", digits: 1 },
  libs: { value: 17, unit: "", digits: 0 },
  deps: { value: 0, unit: "", digits: 0 },
  workspaces: { value: 9, unit: "", digits: 0 },
}

const NB = "\u00a0"

function formatMetric(entry) {
  if (!entry) return null
  const num = entry.value.toFixed(entry.digits)
  return entry.unit ? num + NB + entry.unit : num
}

export function lookup(key) {
  if (key === "version") return release.version
  return formatMetric(metrics[key])
}

export function bindMetrics(root = document, { warnDrift = true } = {}) {
  const drift = []
  for (const el of root.querySelectorAll("[data-n]")) {
    const text = lookup(el.dataset.n)
    if (text === null || el.textContent === text) continue
    if (el.textContent.replace(/\s/g, " ").trim() !== text.replace(/\s/g, " ")) {
      drift.push(`${el.dataset.n}: "${el.textContent.trim()}" -> "${text}"`)
    }
    el.textContent = text
  }
  if (warnDrift && drift.length && (location.hostname === "localhost" || location.hostname === "127.0.0.1")) {
    console.warn("bloodslides metric drift:\n" + drift.join("\n"))
  }
}

// Optionally refresh version and DMG size from the latest GitHub Release.
// Silently keeps the baked-in values if offline, rate-limited, or before the first release.
export async function syncLatestRelease(root = document) {
  if (typeof fetch !== "function") return
  const ctrl = typeof AbortController !== "undefined" ? new AbortController() : null
  const timer = ctrl ? setTimeout(() => ctrl.abort(), 4000) : 0
  try {
    const res = await fetch(`https://api.github.com/repos/${release.repo}/releases/latest`, {
      headers: { Accept: "application/vnd.github+json" },
      signal: ctrl?.signal,
    })
    if (!res.ok) return
    const data = await res.json()
    let updated = false
    if (typeof data.tag_name === "string" && data.tag_name) {
      release.version = data.tag_name.replace(/^v/, "")
      updated = true
    }
    const assets = Array.isArray(data.assets) ? data.assets : []
    const dmgAsset = assets.find((a) => a.name === release.assetName) || assets.find((a) => /\.dmg$/i.test(a.name || ""))
    if (dmgAsset && typeof dmgAsset.size === "number" && dmgAsset.size > 0) {
      const mb = dmgAsset.size / 1_000_000
      metrics.dmg.value = mb
      metrics.dmgShort.value = mb
      updated = true
    }
    if (updated) bindMetrics(root, { warnDrift: false })
  } catch {
    // Keep baked-in static metrics.
  } finally {
    if (timer) clearTimeout(timer)
  }
}

// Copy buttons using Invoker Commands (`command="--copy" commandfor="..."`)
// with a click fallback when CommandEvent is unsupported.
const copyTimers = new WeakMap()
let lastAnnouncement = ""

function reportCopy(button, ok) {
  const tip = button.nextElementSibling
  if (!tip) return
  clearTimeout(copyTimers.get(button))
  button.removeAttribute("data-copied")
  button.removeAttribute("data-failed")

  let message = ok ? "Copied" : "Copy failed"
  if (message === lastAnnouncement) message += "\u00a0"
  lastAnnouncement = message

  tip.textContent = ""
  void button.offsetWidth
  button.setAttribute(ok ? "data-copied" : "data-failed", "")
  requestAnimationFrame(() => {
    tip.textContent = message
  })

  copyTimers.set(
    button,
    setTimeout(() => {
      button.removeAttribute("data-copied")
      button.removeAttribute("data-failed")
      tip.textContent = ""
    }, 2000),
  )
}

function legacyCopy(text) {
  const previousFocus = document.activeElement
  const field = Object.assign(document.createElement("textarea"), { value: text })
  field.setAttribute("readonly", "")
  field.style.cssText = "position:fixed;inset-block-start:0;opacity:0"
  document.body.append(field)
  field.select()
  try {
    return document.execCommand("copy")
  } finally {
    field.remove()
    previousFocus?.focus({ preventScroll: true })
  }
}

async function copyTarget(button, target) {
  const text = target.matches("input, textarea") ? target.value : target.innerText.trim()
  if (!text) return
  try {
    await navigator.clipboard.writeText(text)
    reportCopy(button, true)
  } catch {
    if (legacyCopy(text)) {
      reportCopy(button, true)
    } else {
      reportCopy(button, false)
    }
  }
}

export function bindCopyButtons() {
  if ("CommandEvent" in window) {
    document.addEventListener(
      "command",
      (event) => {
        if (event.command === "--copy" && event.source && event.target) {
          copyTarget(event.source, event.target)
        }
      },
      true,
    )
  } else {
    document.addEventListener("click", (event) => {
      if (event.defaultPrevented) return
      const button = event.target.closest('button[command="--copy"]')
      if (!button) return
      const target = document.getElementById(button.getAttribute("commandfor") || "")
      if (target) copyTarget(button, target)
    })
  }
}

export function bindBuildToggle() {
  const toggle = document.querySelector("[data-toggle-build]")
  const box = document.querySelector("[data-build-cmd]")
  if (!toggle || !box) return
  toggle.addEventListener("click", (e) => {
    e.preventDefault()
    const willOpen = box.hidden
    box.hidden = !willOpen
    toggle.setAttribute("aria-expanded", String(willOpen))
    if (willOpen) {
      box.scrollIntoView({ block: "nearest", behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" })
    }
  })
}
