// Interactive virtual workspace deck for bloodslides.
// Runs the real compiled bloodslides.engine (src/engine.blood -> bloodslides_engine.wasm)
// for workspace switching, layout cycling, focus cycling, floating toggles, and exact
// compute_layout_ops window rectangles, with a JS fallback when opened without HTTP.

const LAYOUTS = ["monocle", "split-h", "split-v"]
const LAYOUT_LABELS = {
  monocle: "Monocle",
  "split-h": "Split H",
  "split-v": "Split V",
}

const WINDOWS_META = [
  {
    id: 1,
    ws: 1,
    app: "Ghostty",
    title: "~/projects/bloodslides — blood build --release",
    tag: "terminal",
    lines: [
      "$ blood check && blood lint",
      "  ok  0 warnings, 0 errors (142 ms)",
      "$ sh scripts/build_app.sh",
      "  built bloodslides.app (2.18 MB)",
      "$ open bloodslides.app",
    ],
  },
  {
    id: 2,
    ws: 1,
    app: "Zed",
    title: "src/engine.blood — bloodslides",
    tag: "editor",
    lines: [
      "pub fn switch_workspace(mut eng: WmEngine, target_ws: u64) {",
      "    let ws = clamp_ws(target_ws)",
      "    eng.active_workspace = ws",
      "    ensure_workspace_focus(mut eng, ws)",
      "}",
    ],
  },
  {
    id: 3,
    ws: 2,
    app: "Safari",
    title: "blood-lang.org — Language Reference",
    tag: "browser",
    lines: [
      "Algebraic Effects & Native FFI",
      "Zero-cost Objective-C and C bridging via package.blood.",
      "Direct Cocoa, CoreGraphics, QuartzCore & Metal bindings.",
    ],
  },
  {
    id: 4,
    ws: 2,
    app: "Preview",
    title: "Metal Frame Graph · 120 Hz",
    tag: "docs",
    lines: [
      "Snapshot transition: 160 ms ease-out",
      "GPU capture via ScreenCaptureKit",
      "Parked windows: corner-pinned, zero Spaces lag",
    ],
  },
  {
    id: 5,
    ws: 3,
    app: "Linear",
    title: "BS-14 · Follow externally activated windows",
    tag: "issues",
    lines: [
      "Status: Done · Commit 9a53cf9",
      "Auto-follow focus when an app activates on another workspace.",
      "Rule match: ~/.config/bloodslides/config.json",
    ],
  },
  {
    id: 6,
    ws: 3,
    app: "Slack",
    title: "#bloodslides — release-0.1.0",
    tag: "chat",
    lines: [
      "binary: 1.88 MB · app bundle: 2.18 MB · zip: 1.11 MB",
      "three-finger swipe feels instant on internal & external trackpads",
    ],
  },
  {
    id: 7,
    ws: 4,
    app: "bloodslides",
    title: "Control Center · Themes & App Rules",
    tag: "settings",
    lines: [
      "Default layout: Monocle · Inner gap: 8 px",
      "Theme: Auto (Blood 12:00 AM – 6:00 AM)",
      "Rules: Ghostty → 1 · Safari → 2 · Slack → 3",
    ],
  },
  {
    id: 8,
    ws: 4,
    app: "Calculator",
    title: "Floating · ⌥F",
    tag: "float",
    lines: [
      "2.18 MB / 1.11 MB = 1.96× zip ratio",
      "Floating window stays above tiled layers",
    ],
  },
]

// Initial packed state matching src/web_demo.blood:
// [active_ws, prev_ws, ws1..4_layout, ws1..4_focused_id, win1..8_ws, win1..8_float, focused_win_id]
const INITIAL_STATE = [
  1, 2,
  0, 1, 2, 0,
  1, 3, 5, 7,
  1, 1, 2, 2, 3, 3, 4, 4,
  0, 0, 0, 0, 0, 0, 0, 1,
  1,
]

async function loadBloodWasm() {
  if (typeof WebAssembly === "undefined") return null
  try {
    let result
    const res = await fetch("./bloodslides_engine.wasm")
    if (!res.ok) return null
    const bytes = await res.arrayBuffer()
    result = await WebAssembly.instantiate(bytes, {})
    const e = result.instance.exports
    if (e.__wasm_call_ctors) e.__wasm_call_ctors()
    const statePtr = e.blood_alloc(27 * 4, 16) >>> 0
    const rectsPtr = e.blood_alloc(32 * 8, 16) >>> 0
    if (!statePtr || !rectsPtr) return null
    return {
      step(cmd, arg, viewW, viewH, stateArr) {
        new Int32Array(e.memory.buffer, statePtr, 27).set(stateArr)
        const rc = e.bs_web_step(cmd, arg, viewW, viewH, statePtr, 27, rectsPtr, 32)
        if (rc !== 0) return null
        return {
          state: Array.from(new Int32Array(e.memory.buffer, statePtr, 27)),
          rects: Array.from(new Float64Array(e.memory.buffer, rectsPtr, 32)),
        }
      },
    }
  } catch {
    return null
  }
}

// Pure JS mirror of compute_layout_ops used only as a fallback if WASM cannot be fetched (e.g. file://).
function fallbackStep(cmd, arg, viewW, viewH, prev) {
  const s = prev.slice()
  const active = s[0]
  if (cmd === 1 && arg >= 1 && arg <= 4 && arg !== active) {
    s[1] = active
    s[0] = arg
    s[26] = s[6 + arg - 1]
  } else if (cmd === 2 && s[1] >= 1 && s[1] <= 4 && s[1] !== active) {
    const p = s[1]
    s[1] = active
    s[0] = p
    s[26] = s[6 + p - 1]
  } else if (cmd === 3) {
    s[2 + active - 1] = (s[2 + active - 1] + 1) % 3
  } else if (cmd === 4) {
    const ids = []
    for (let i = 0; i < 8; i++) if (s[10 + i] === active) ids.push(i + 1)
    if (ids.length) {
      const idx = ids.indexOf(s[6 + active - 1])
      const next = ids[(idx + 1) % ids.length]
      s[6 + active - 1] = next
      s[26] = next
    }
  } else if (cmd === 5 && arg >= 1 && arg <= 8) {
    const ws = s[10 + arg - 1]
    if (ws !== active) s[1] = active
    s[0] = ws
    s[6 + ws - 1] = arg
    s[26] = arg
  } else if (cmd === 6) {
    const fid = s[6 + active - 1]
    if (fid >= 1 && fid <= 8) s[18 + fid - 1] = s[18 + fid - 1] ? 0 : 1
  }

  const rects = new Array(32).fill(0)
  const pad = 10
  const gap = 8
  const uw = Math.max(100, viewW - pad * 2)
  const uh = Math.max(100, viewH - pad * 2)
  const fw = viewW * 0.68
  const fh = viewH * 0.72
  const fx = (viewW - fw) * 0.5
  const fy = (viewH - fh) * 0.5

  for (let ws = 1; ws <= 4; ws++) {
    const mode = s[2 + ws - 1]
    const managed = []
    for (let i = 0; i < 8; i++) {
      if (s[10 + i] !== ws) continue
      if (s[18 + i]) {
        rects[i * 4] = fx
        rects[i * 4 + 1] = fy
        rects[i * 4 + 2] = fw
        rects[i * 4 + 3] = fh
      } else {
        managed.push(i)
      }
    }
    const n = managed.length
    managed.forEach((i, idx) => {
      if (mode === 0 || n === 1) {
        rects[i * 4] = pad
        rects[i * 4 + 1] = pad
        rects[i * 4 + 2] = uw
        rects[i * 4 + 3] = uh
      } else if (mode === 1) {
        const w = (uw - gap * (n - 1)) / n
        rects[i * 4] = pad + idx * (w + gap)
        rects[i * 4 + 1] = pad
        rects[i * 4 + 2] = w
        rects[i * 4 + 3] = uh
      } else {
        const h = (uh - gap * (n - 1)) / n
        rects[i * 4] = pad
        rects[i * 4 + 1] = pad + idx * (h + gap)
        rects[i * 4 + 2] = uw
        rects[i * 4 + 3] = h
      }
    })
  }
  return { state: s, rects }
}

export function initStage() {
  const root = document.querySelector("[data-stage]")
  if (!root) return

  const viewport = root.querySelector("[data-stage-viewport]")
  const track = root.querySelector("[data-stage-track]")
  const wsButtons = [...root.querySelectorAll("[data-ws-btn]")]
  const layoutBtn = root.querySelector("[data-action-layout]")
  const cycleBtn = root.querySelector("[data-action-cycle]")
  const floatBtn = root.querySelector("[data-action-float]")
  const statusWs = root.querySelector("[data-status-ws]")
  const statusLayout = root.querySelector("[data-status-layout]")
  const statusApp = root.querySelector("[data-status-app]")
  const statusEngine = root.querySelector("[data-status-engine]")
  const live = root.querySelector("[data-stage-live]")

  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)")

  let wasmEngine = null
  let state = INITIAL_STATE.slice()
  let rects = new Array(32).fill(0)
  let dragOffset = 0
  let dragging = false
  let pointerStartX = 0
  let pointerId = null
  let wheelAccum = 0
  let wheelCooldown = 0

  const cardById = new Map()
  const slides = []

  function viewportSize() {
    return {
      w: Math.max(320, viewport.clientWidth || 680),
      h: Math.max(180, viewport.clientHeight || 224),
    }
  }

  function buildSlides() {
    track.innerHTML = ""
    slides.length = 0
    cardById.clear()

    for (let ws = 1; ws <= 4; ws++) {
      const slide = document.createElement("div")
      slide.className = "ws-slide"
      slide.dataset.ws = String(ws)

      const canvas = document.createElement("div")
      canvas.className = "ws-canvas"

      for (const meta of WINDOWS_META) {
        if (meta.ws !== ws) continue
        const card = document.createElement("div")
        card.className = "mock-win"
        card.dataset.winId = String(meta.id)
        card.setAttribute("role", "button")
        card.setAttribute("aria-label", `Focus ${meta.app}`)

        const bar = document.createElement("div")
        bar.className = "mock-bar"
        bar.innerHTML =
          `<span class="mock-dots" aria-hidden="true"><i></i><i></i><i></i></span>` +
          `<span class="mock-title"></span>` +
          `<span class="mock-badge"></span>`
        bar.querySelector(".mock-title").textContent = `${meta.app} — ${meta.title}`
        bar.querySelector(".mock-badge").textContent = meta.tag

        const body = document.createElement("div")
        body.className = "mock-body"
        for (const line of meta.lines) {
          const row = document.createElement("div")
          row.className = "mock-line"
          row.textContent = line
          body.append(row)
        }

        card.append(bar, body)
        card.addEventListener("click", (e) => {
          if (Math.abs(dragOffset) > 6) return
          e.stopPropagation()
          runStep(5, meta.id)
        })
        card.addEventListener("keydown", (e) => {
          if (e.key === "Enter" || e.key === " ") {
            e.preventDefault()
            runStep(5, meta.id)
          }
        })

        canvas.append(card)
        cardById.set(meta.id, card)
      }

      slide.append(canvas)
      track.append(slide)
      slides.push(slide)
    }
  }

  function runStep(cmd, arg = 0, announce = false) {
    const { w, h } = viewportSize()
    const out = wasmEngine
      ? wasmEngine.step(cmd, arg, w, h, state)
      : fallbackStep(cmd, arg, w, h, state)
    if (out) {
      state = out.state
      rects = out.rects
    }
    render(announce)
  }

  function render(announce = false) {
    const activeWs = state[0]
    const pct = -(activeWs - 1) * 100
    track.style.transition = dragging || reduced.matches
      ? "none"
      : "transform 280ms cubic-bezier(0.22, 1, 0.36, 1)"
    track.style.transform = `translate3d(calc(${pct}% + ${dragOffset}px), 0, 0)`

    for (let ws = 1; ws <= 4; ws++) {
      const slide = slides[ws - 1]
      const isCurrent = ws === activeWs
      slide.setAttribute("aria-hidden", String(!isCurrent))
    }

    for (let i = 0; i < WINDOWS_META.length; i++) {
      const meta = WINDOWS_META[i]
      const card = cardById.get(meta.id)
      if (!card) continue
      const ws = state[10 + i]
      const layoutCode = state[2 + ws - 1]
      const focusedId = state[6 + ws - 1]
      const isFocused = meta.id === focusedId
      const isFloating = state[18 + i] !== 0
      const isBack = layoutCode === 0 && !isFocused && !isFloating

      const base = i * 4
      card.style.left = `${rects[base]}px`
      card.style.top = `${rects[base + 1]}px`
      card.style.width = `${rects[base + 2]}px`
      card.style.height = `${rects[base + 3]}px`

      card.classList.toggle("is-focused", isFocused)
      card.classList.toggle("is-floating", isFloating)
      card.classList.toggle("is-back", isBack)
      card.tabIndex = ws === activeWs ? 0 : -1
    }

    for (const btn of wsButtons) {
      const wsNum = Number(btn.dataset.wsBtn) + 1
      const selected = wsNum === activeWs
      btn.setAttribute("aria-pressed", String(selected))
      btn.classList.toggle("is-active", selected)
    }

    const layoutKey = LAYOUTS[state[2 + activeWs - 1]] || "monocle"
    const focusedId = state[6 + activeWs - 1]
    const focusedMeta = WINDOWS_META[focusedId - 1]

    if (statusWs) statusWs.textContent = String(activeWs)
    if (statusLayout) statusLayout.textContent = LAYOUT_LABELS[layoutKey]
    if (statusApp && focusedMeta) statusApp.textContent = focusedMeta.app
    if (floatBtn && focusedId >= 1 && focusedId <= 8) {
      const isFloat = state[18 + focusedId - 1] !== 0
      floatBtn.setAttribute("aria-pressed", String(isFloat))
      floatBtn.classList.toggle("is-active", isFloat)
    }
    if (announce && live && focusedMeta) {
      live.textContent = `Workspace ${activeWs}, ${LAYOUT_LABELS[layoutKey]}, ${focusedMeta.app}`
    }
  }

  for (const btn of wsButtons) {
    btn.addEventListener("click", () => runStep(1, Number(btn.dataset.wsBtn) + 1, true))
  }
  if (layoutBtn) layoutBtn.addEventListener("click", () => runStep(3, 0, true))
  if (cycleBtn) cycleBtn.addEventListener("click", () => runStep(4, 1, true))
  if (floatBtn) floatBtn.addEventListener("click", () => runStep(6, 0, true))

  // Pointer drag to simulate three-finger horizontal swipe
  viewport.addEventListener("pointerdown", (e) => {
    if (e.button !== 0) return
    dragging = true
    pointerId = e.pointerId
    pointerStartX = e.clientX
    dragOffset = 0
    viewport.setPointerCapture(pointerId)
    render()
  })

  viewport.addEventListener("pointermove", (e) => {
    if (!dragging || e.pointerId !== pointerId) return
    const dx = e.clientX - pointerStartX
    const activeWs = state[0]
    const atStart = activeWs === 1 && dx > 0
    const atEnd = activeWs === 4 && dx < 0
    dragOffset = atStart || atEnd ? dx * 0.25 : dx
    render()
  })

  function endDrag(e) {
    if (!dragging || e.pointerId !== pointerId) return
    dragging = false
    const threshold = Math.min(72, viewport.clientWidth * 0.16)
    const dx = dragOffset
    dragOffset = 0
    const activeWs = state[0]
    if (dx < -threshold && activeWs < 4) {
      runStep(1, activeWs + 1, true)
    } else if (dx > threshold && activeWs > 1) {
      runStep(1, activeWs - 1, true)
    } else {
      render()
    }
    pointerId = null
  }

  viewport.addEventListener("pointerup", endDrag)
  viewport.addEventListener("pointercancel", endDrag)

  // Horizontal trackpad swipe over the viewport
  viewport.addEventListener(
    "wheel",
    (e) => {
      if (Math.abs(e.deltaX) <= Math.abs(e.deltaY) || Math.abs(e.deltaX) < 6) return
      e.preventDefault()
      const now = performance.now()
      if (now < wheelCooldown) return
      wheelAccum += e.deltaX
      if (Math.abs(wheelAccum) >= 42) {
        const activeWs = state[0]
        if (wheelAccum > 0 && activeWs < 4) runStep(1, activeWs + 1, true)
        else if (wheelAccum < 0 && activeWs > 1) runStep(1, activeWs - 1, true)
        wheelAccum = 0
        wheelCooldown = now + 320
      }
    },
    { passive: false },
  )

  // Keyboard shortcuts when focus is inside the stage card
  root.addEventListener("keydown", (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return
    if (e.key >= "1" && e.key <= "4") {
      e.preventDefault()
      runStep(1, Number(e.key), true)
    } else if (e.key === "ArrowRight") {
      e.preventDefault()
      runStep(1, Math.min(4, state[0] + 1), true)
    } else if (e.key === "ArrowLeft") {
      e.preventDefault()
      runStep(1, Math.max(1, state[0] - 1), true)
    } else if (e.key === "m" || e.key === "M") {
      e.preventDefault()
      runStep(3, 0, true)
    } else if (e.key === "j" || e.key === "J") {
      e.preventDefault()
      runStep(4, 1, true)
    } else if (e.key === "k" || e.key === "K") {
      e.preventDefault()
      runStep(4, 0, true)
    } else if (e.key === "f" || e.key === "F") {
      e.preventDefault()
      runStep(6, 0, true)
    } else if (e.key === "`") {
      e.preventDefault()
      runStep(2, 0, true)
    }
  })

  const ro = new ResizeObserver(() => runStep(0))
  ro.observe(viewport)

  buildSlides()
  runStep(0)

  loadBloodWasm().then((engine) => {
    if (!engine) return
    wasmEngine = engine
    if (statusEngine) {
      statusEngine.textContent = "Blood WASM"
      statusEngine.hidden = false
    }
    runStep(0)
  })
}
