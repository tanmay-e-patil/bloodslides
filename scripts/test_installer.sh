#!/bin/sh
# shellcheck disable=SC2016
# Integration test on macOS. Only replace a disposable app and never launch it.
set -eu
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/Applications"
sed -e 's|^    dest=/Applications$|    dest="$TEST_ROOT/Applications"|' \
    -e 's/if pgrep -x bloodslides/if false/' \
    -e 's/^    open "\$target" ||.*/    echo "$target" > "$TEST_ROOT\/opened"/' \
    docs/install.sh > "$tmp/install.sh"
grep -q 'dest="$TEST_ROOT/Applications"' "$tmp/install.sh"
grep -q 'TEST_ROOT/opened' "$tmp/install.sh"
export TEST_ROOT="$tmp"
app="$tmp/Applications/bloodslides.app"
if sh "$tmp/install.sh" '../main'; then exit 1; fi
sh "$tmp/install.sh" v0.2.0
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = 0.2.0
test "$(cat "$tmp/opened")" = "$app"
xattr -p com.apple.quarantine "$app"
sh "$tmp/install.sh"
test "$(cat "$tmp/opened")" = "$app"
codesign --verify --deep --strict "$app"
xattr -p com.apple.quarantine "$app"
test "$(ls -A "$tmp/Applications")" = bloodslides.app
echo "Installer tests passed"
