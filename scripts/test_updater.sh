#!/bin/sh
set -eu
tmp=$(mktemp -d)
trap 'if [ -d "$tmp/mount/bloodslides.app" ]; then hdiutil detach "$tmp/mount"; fi; rm -rf "$tmp"' EXIT
hdiutil attach -readonly -nobrowse -mountpoint "$tmp/mount" dist/bloodslides-macos-arm64.dmg
app="$tmp/bloodslides.app"
ditto "$tmp/mount/bloodslides.app" "$app"
hdiutil detach "$tmp/mount"
codesign --verify --deep --strict "$app"
plutil -replace CFBundleIdentifier -string "com.bloodslides.updater-test" "$app/Contents/Info.plist"
plutil -replace SUEnableAutomaticChecks -bool NO "$app/Contents/Info.plist"
clang -fobjc-arc -framework Cocoa native/updater_test.m -o "$app/Contents/MacOS/bloodslides"
codesign --force --sign - "$app"
"$app/Contents/MacOS/bloodslides"
