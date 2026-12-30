#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'if [ -d "$tmp/mount/bloodslides.app" ]; then hdiutil detach "$tmp/mount"; fi; rm -rf "$tmp"' EXIT
dmg="${1:-$(ls -t dist/bloodslides-*-macos-arm64.dmg dist/bloodslides-macos-arm64.dmg 2>/dev/null | head -n 1)}"
hdiutil attach -readonly -nobrowse -mountpoint "$tmp/mount" "$dmg"
app="$tmp/bloodslides.app"
ditto "$tmp/mount/bloodslides.app" "$app"
hdiutil detach "$tmp/mount"
codesign --verify --deep --strict "$app"
plutil -replace CFBundleIdentifier -string "com.bloodslides.updater-test" "$app/Contents/Info.plist"
plutil -replace SUEnableAutomaticChecks -bool NO "$app/Contents/Info.plist"
clang -fobjc-arc -framework Cocoa native/updater_test.m -o "$app/Contents/MacOS/bloodslides"
codesign --force --sign - "$app"
"$app/Contents/MacOS/bloodslides"
