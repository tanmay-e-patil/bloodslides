<img src="assets/icon.svg" width="64" height="64" alt="">

# bloodslides

[![Latest release](https://img.shields.io/github/v/release/tanmay-e-patil/bloodslides)](https://github.com/tanmay-e-patil/bloodslides/releases/latest) [![Written in Blood](https://img.shields.io/badge/written%20in-Blood-8b0000)](https://blood-lang.org)

Bloodslides is a menu bar window manager for Apple silicon Macs running macOS 15 or later, written in [Blood](https://blood-lang.org). Group windows into workspaces called *slides* and switch between them with a shortcut or a three-finger swipe.

**[Download for macOS](https://github.com/tanmay-e-patil/bloodslides/releases/latest)** · [Website](https://bloodslides.tanmayep.dev?utm_source=github&utm_medium=readme) · [Release notes](https://github.com/tanmay-e-patil/bloodslides/releases/latest) · [Watch the 28-second demo](docs/bloodslides-demo.mp4)

[![Bloodslides showing slide 2 selected in the Liquid Glass HUD](docs/bloodslides-demo.jpg)](docs/bloodslides-demo.mp4)

## Get started

1. Open the downloaded DMG and drag **bloodslides** into **Applications**.
2. Launch it from Applications. Choose **Grant Access** and enable Bloodslides in **System Settings → Privacy & Security → Accessibility** so it can move and resize windows.
3. Focus a window and press **Option + Shift + 2** to send it to slide 2. Press **Option + 2** to switch there, then **Option + Tab** to go back.

Apple has not notarized this release. On first launch, if macOS cannot verify the developer, review [Apple's guidance](https://support.apple.com/en-us/102445) before deciding whether to open it.

### Install via Terminal

Quit Bloodslides first. [Review the installer](docs/install.sh), then run this command to install the latest stable GitHub release in Applications. It checks the DMG against GitHub’s SHA-256 digest and opens the app. No compiler or sudo required.

```sh
curl -fsSL https://bloodslides.tanmayep.dev/install.sh | sh
```

To choose a specific release, pass its tag. This selects the initial version only. Automatic updates can still install a newer release.

```sh
curl -fsSL https://bloodslides.tanmayep.dev/install.sh | sh -s -- v0.2.0
```

## Manage your windows

Choose **Open bloodslides** from the menu bar to change settings. Closing the settings window keeps Bloodslides running.

- Give the focused window the full workspace in Monocle, split the slide horizontally or vertically, or let individual windows float.
- Set app rules to send an app to a specific slide whenever it opens or make its windows float by default.
- Adjust gaps and margins, use the full screen, or schedule the Blood and Clean themes.
- Choose **Disable bloodslides** to restore parked windows and pause shortcuts and gestures, then **Enable bloodslides** to resume. **Quit bloodslides** restores windows and exits.

Screen Recording is optional. Enable **Snapshot animations** in **Theme & Sound** to use window snapshots during transitions; without permission, windows move directly.

## Default shortcuts

| Shortcut | Action |
|---|---|
| Three-finger swipe left / right | Switch slides |
| `Option + ←` / `Option + →` | Go to the previous or next slide with windows |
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

In **Shortcuts**, select an action and press a new combination to save it immediately. Press Escape to cancel. Use **Choose manually** and **Save** to pick keys from a list, or **Disable** to free a shortcut. Bloodslides saves settings in `~/.config/bloodslides/config.json`.

### Trackpad

To avoid switching macOS Spaces at the same time, open **System Settings → Trackpad → More Gestures** and set **Swipe between full-screen applications** to four fingers or turn it off.

Connect external trackpads before launching Bloodslides. Gestures depend on the private macOS MultitouchSupport framework. Keyboard shortcuts still work if it is unavailable, and you can turn off swipes in **Shortcuts**.

## Updates

If you are using 0.1.0, quit Bloodslides and replace it with the [latest download](https://github.com/tanmay-e-patil/bloodslides/releases/latest). Starting with 0.2.0, release builds check hourly and download updates in the background. Choose **Restart to Update** when ready or let the update install when you quit.

Use **Check for Updates…** in the menu bar to check manually.

## Built with Blood

The workspace engine, configuration, and settings UI are written in [Blood](https://blood-lang.org) using its `ui` package. Objective-C FFI bindings handle the macOS system APIs.

## Build from source

Install the [Blood toolchain](https://blood-lang.org) and Xcode Command Line Tools, then run the following from the repository root.

```sh
blood check && blood lint
blood test
sh scripts/build_app.sh && open bloodslides.app
```

Local development builds omit the automatic updater.

## Release checks

Maintainers with the Sparkle signing key can run `VERSION=0.2.2 sh scripts/release.sh --local` to test packaging without publishing. Use the intended version for each build. Run `node scripts/test_downloads.mjs` to test the website counter offline.

The release script verifies the app inside the DMG and packages that same app as `bloodslides-update.zip` for Sparkle. It signs the update and feed, checks the website rendering, and publishes both archives alongside `appcast.xml` and `build-stats.json`. The Ubuntu website workflow checks sizes and SHA-256 digests against GitHub release metadata without downloading either archive. Website sync requires a release with all four assets.

The website counts GitHub DMG downloads for stable releases starting with v0.2.2, when Sparkle and CI stopped downloading the installer. The counter appears at 100 downloads and caches the total in the browser tab for ten minutes. Repeat downloads still count.

## License

This repository does not currently include a license.
