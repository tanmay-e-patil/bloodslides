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

Screen Recording is optional. Choose **Snapshot Animations** in the menu bar
to request it for animated window transitions. Without access, Bloodslides
moves windows directly. Rehearsing a DMG release uses a temporary build
directory and leaves the local development app and its signature intact.

## App updates

Release DMGs include Sparkle 2.11.1. Install the app in Applications, then use
**Check for Updates…** in the menu bar or Settings sidebar. Hourly checks and
automatic downloads are enabled by default. Toggle **Automatically Check for
Updates** in the menu bar to opt out of scheduled checks. A staged update can
install on quit or via **Restart to Update**. A read-only installation links
to GitHub Releases. The first updater-enabled version requires a manual install.

The menu bar daemon owns Sparkle. Settings reads the status and sends commands
over the existing daemon socket. Before a requested relaunch the daemon saves
the workspace session. AppKit termination also stops observers and restores
parked windows. Regular development builds and the standalone executable omit
Sparkle. The release script embeds it only in the DMG staging directory because
Blood rejects framework symlinks inside a source package.

### Local release rehearsal

Run on Apple Silicon with the release signing key in the login Keychain under
the Sparkle account `com.bloodslides.app`. The pinned SDK downloads to
`~/Library/Caches/bloodslides` and is checked against its SHA-256 digest.
Keep a secure backup of the original Sparkle private key outside this repo.
A new key cannot sign updates for installed builds that trust the existing key.

```sh
VERSION=0.2.0 sh scripts/release.sh --local
sh scripts/test_updater.sh
sh scripts/test_release_site.sh
```

The first command builds an ad-hoc DMG and signs and verifies both the DMG
and appcast with Sparkle. These artifacts use production URLs. Do not distribute
local builds. The second command loads the packaged updater in a disposable
test app with scheduled checks off and exercises simulated restart callbacks.
It does not replace a running installation. The third command renders a temporary
website from those artifacts, checks repeat runs and rejects mismatched assets.

### Unnotarized releases

Before Developer ID enrollment, use `VERSION=0.2.0 sh scripts/release.sh --unnotarized --draft`
to prepare an ad-hoc build. Review the draft and verify the assets before
publishing it. Without `--draft` this publishes immediately. Sparkle still
requires signed feeds and verifies downloads before extraction. Apple has
not checked this build for malware. See [Apple’s guidance](https://support.apple.com/en-us/102445)
for Gatekeeper alerts. Use the manual DMG if updates fail. Switching signing
identities can require granting permissions again.

### Production

Install a Developer ID Application certificate and configure a notarytool
Keychain profile. Authenticate GitHub CLI and push the release commit first.
Use a stable three-part version greater than the latest release. Sparkle uses
the same dotted version for comparison and display.

```sh
NOTARY_PROFILE=bloodslides VERSION=0.2.0 sh scripts/release.sh --draft
```

This signs nested components and the app with hardened runtime, notarizes
and staples the app and DMG, verifies Sparkle signatures, and creates a GitHub
draft with the DMG, appcast and build-stats.json. The release script uses
releases/<version>.html for GitHub and embedded Sparkle notes when present.
Otherwise GitHub generates notes. Omitting `--draft`
publishes immediately. Review the draft, then publish as the latest stable
release so the feed resolves at
`https://github.com/tanmay-e-patil/bloodslides/releases/latest/download/appcast.xml`.
Never replace a published DMG under an existing version. Publish fixes under
a higher version. Before broad rollout, test two signed versions on a separate
Mac or test account, including staged restart, normal quit, window restoration,
Accessibility access, failed downloads and manual checks with scheduling off.

### Website publishing

Publishing the latest stable release runs **Sync release website** in GitHub
Actions. The job checks the version, DMG size and SHA-256 against the packaged
measurements and checks the feed references that installer. It commits only
docs/index.html to main. Existing hosting deploys from main/docs. The chart,
download button and release notes link point at the same version. No Apple
credentials or Sparkle private keys are needed by the website job.

Local builds, drafts and prereleases leave the website alone. To retry after
a failure, run **Sync release website** manually on main. It reads the current
latest release and skips a commit if nothing changed. Releases before 0.2.0
lack the required metadata. The workflow needs contents write access on main.
