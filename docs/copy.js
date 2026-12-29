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
