<img src="assets/icon.svg" width="64" height="64" alt="">

# bloodslides

A **monocle-first**, AeroSpace-inspired virtual workspace window manager for macOS, written in the [Blood](https://blood-lang.org) programming language with a native GPU-accelerated GUI styled in the Hex design language.

## Features

- **Monocle-first workspaces (`1..9`)**: Active windows automatically maximize to fill your screen without macOS native fullscreen Spaces animations.
- **AeroSpace-style instant switching**: Inactive workspace windows are parked at the screen corner and restored instantaneously on workspace switch.
- **Flexible layouts per workspace**: Toggle any workspace between **Monocle**, **Split H**, and **Split V**, or mark individual windows as **Floating**.
- **App-to-workspace rules**: Automatically route apps (e.g. `Safari`, `Ghostty`, `Slack`) to designated workspaces and floating states, saved to `~/.config/bloodslides/config.json`.
- **Menu bar & Dock padding / Full-bleed**: Respect macOS `visibleFrame` or expand edge-to-edge with configurable outer padding and inner split gaps.
- **Native Blood GUI (`pkg/ui`)**: Two-pane Hex-style dark desktop control center with squircle cards, hairline borders, tabular monospace keycaps, and spring-animated controls.

## Global Shortcuts

| Shortcut | Action |
|---|---|
| Three-finger swipe left / right | Next / previous workspace, stopping at 1 and 9 (toggleable in Shortcuts) |
| `Option + ←` / `Option + →` | Previous / next workspace, stopping at 1 and 9 |
| `Option + 1–9 / A–Z` | Switch to a slide |
| `Option + Tab` | Switch to the last visited slide |
| `Option + Shift + 1–9 / A–Z` | Move the focused window to a slide |
| `Option + ]` / `Option + [` | Focus the next / previous window |
| `Option + /` | Cycle layout |
| `Option + ,` | Toggle floating |
| `Option + .` | Sync layout |
| `Option + ;` | Flip the split axis |
| `Option + =` / `Option + -` | Grow / shrink the focused pane |
| `Option + '` | Swap panes |

In **Shortcuts**, click a row or use Tab and Return, then press a new combination. Escape cancels. **Choose manually** opens a key picker. For slide ranges, pick modifiers and Bloodslides adds the destination key.

Valid recordings save immediately to `~/.config/bloodslides/config.json`. Manual changes take effect when you choose **Save**. If another action uses the combination, you can swap compatible shortcuts. A single key cannot replace an entire slide range.

Choose **Disable** to release a shortcut. Hover over an edited row or open it to reset that action. **Restore Defaults** resets all keyboard bindings and the trackpad gesture after confirmation. **Undo** is available briefly after a change.

### Trackpad setup

In **System Settings → Trackpad → More Gestures**, set **Swipe between full-screen applications** to four fingers or turn it off so a three-finger swipe won’t also switch macOS Spaces. Avoid assigning three fingers to page navigation or dragging.

Bloodslides listens globally using the private macOS MultitouchSupport framework. Connect external trackpads before launching. If the framework is unavailable, keyboard shortcuts still work.

## Build & Run

Requires macOS 15+ (Apple Silicon) and the Blood toolchain (`~/.blood/bin/blood`):

```sh
blood test
blood check && blood lint
blood build bloodslides.main -o ./bloodslides
./bloodslides
```

To build and launch the menu bar app, run `sh scripts/build_app.sh && open bloodslides.app`.

With Accessibility access, Bloodslides starts in the menu bar without a Dock icon. Choose **Open bloodslides** from its menu to show the controls. Closing the window keeps workspace management, shortcuts, and gestures running. Choose **Disable bloodslides** to restore parked windows and pause window management, shortcuts, and gestures. The menu bar shows **Off** until you choose **Enable bloodslides** or relaunch the app. Choose **Quit bloodslides** to restore parked windows and exit.

On first launch, click **Grant Access** in the top banner to enable macOS Accessibility permission (`System Settings -> Privacy & Security -> Accessibility`).
