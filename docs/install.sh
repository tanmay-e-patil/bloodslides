#!/bin/sh
# Install a published Bloodslides release on Apple silicon. Optional argument: vX.Y.Z.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

fail() {
    printf 'bloodslides: %s\n' "$1" >&2
    exit 1
}

valid_tag() {
    case "$1" in ''|*[!v0-9.]*) return 1 ;; esac
    printf '%s\n' "$1" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$'
}

cleanup() {
    if [ -n "$stage" ]; then
        if [ -d "$stage/previous.app" ] && [ ! -e "$target" ]; then
            mv "$stage/previous.app" "$target" || echo "Previous app saved in $stage" >&2
        fi
        if [ ! -d "$stage/previous.app" ]; then rm -rf "$stage"; fi
    fi
    if [ "$mounted" = yes ]; then
        hdiutil detach "$tmp/mount" -quiet || return 0
    fi
    rm -rf "$tmp"
}

fetch() {
    curl -q --proto '=https' --proto-redir '=https' -fsSL --retry 2 --connect-timeout 15 --max-time 180 "$1" -o "$2"
}

install_release() {
    [ "$#" -le 1 ] || fail "Usage: sh install.sh [vX.Y.Z]"
    endpoint=latest
    if [ "$#" = 1 ]; then
        valid_tag "$1" || fail "Expected a release tag such as v0.2.0"
        endpoint="tags/$1"
    fi
    [ "$(uname -s)" = Darwin ] && [ "$(sysctl -n hw.optional.arm64)" = 1 ] ||
        fail "An Apple silicon Mac is required."
    [ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || fail "macOS 15 or later is required."
    [ "$(id -u)" -ne 0 ] || fail "Run this installer without sudo."
    dest=/Applications
    target="$dest/bloodslides.app"
    [ -w "$dest" ] || fail "Applications is not writable. Install the DMG manually."
    [ ! -L "$target" ] || fail "Cannot replace a symbolic link."
    if [ -e "$target" ]; then
        [ "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" = com.bloodslides.app ] ||
            fail "Another item already exists at $target."
    fi
    if pgrep -x bloodslides >/dev/null; then fail "Quit bloodslides from the menu bar and try again."; fi

    stage=
    mounted=no
    tmp=$(mktemp -d)
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    repo=tanmay-e-patil/bloodslides
    metadata="$tmp/release.json"
    fetch "https://api.github.com/repos/$repo/releases/$endpoint" "$metadata" ||
        fail "Could not retrieve the release from GitHub."
    tag=$(plutil -extract tag_name raw "$metadata")
    valid_tag "$tag" && [ "$tag" = "${1:-$tag}" ] &&
        [ "$(plutil -extract draft raw "$metadata")" = false ] &&
        [ "$(plutil -extract prerelease raw "$metadata")" = false ] ||
        fail "Expected a published stable release."
    version=${tag#v}
    i=0
    name=
    while candidate=$(plutil -extract "assets.$i.name" raw "$metadata" 2>/dev/null); do
        case "$candidate" in
            "bloodslides-$version-macos-arm64.dmg"|bloodslides-macos-arm64.dmg) name=$candidate; break ;;
        esac
        i=$((i + 1))
    done
    [ -n "$name" ] || fail "No compatible installer for $tag."
    digest=$(plutil -extract "assets.$i.digest" raw "$metadata") || fail "Missing GitHub checksum."
    echo "Downloading bloodslides ${tag}..."
    dmg="$tmp/bloodslides.dmg"
    fetch "https://github.com/$repo/releases/download/$tag/$name" "$dmg"
    hash=$(shasum -a 256 "$dmg")
    [ "sha256:${hash%% *}" = "$digest" ] || fail "DMG checksum mismatch."

    hdiutil attach -quiet -readonly -nobrowse -mountpoint "$tmp/mount" "$dmg"
    mounted=yes
    app="$tmp/mount/bloodslides.app"
    plist="$app/Contents/Info.plist"
    [ ! -L "$app" ] && [ "$(plutil -extract CFBundleIdentifier raw "$plist")" = com.bloodslides.app ] &&
        [ "$(plutil -extract CFBundleShortVersionString raw "$plist")" = "$version" ] ||
        fail "Unexpected application or version."
    stage=$(mktemp -d "$dest/.bloodslides.XXXXXXXX")
    ditto "$app" "$stage/bloodslides.app"
    codesign --verify --deep --strict "$stage/bloodslides.app"
    # curl does not reliably label Internet downloads for macOS first-launch checks.
    xattr -w com.apple.quarantine "0083;$(printf '%x' "$(date +%s)");curl;$(uuidgen)" "$stage/bloodslides.app"
    hdiutil detach -quiet "$tmp/mount"
    mounted=no
    if pgrep -x bloodslides >/dev/null; then fail "Quit bloodslides and try again."; fi
    if [ -e "$target" ]; then mv "$target" "$stage/previous.app"; fi
    mv "$stage/bloodslides.app" "$target"
    rm -rf "$stage/previous.app"
    echo "Installed bloodslides $tag in $dest. macOS may ask for permission to open it."
    open "$target" || fail "Open bloodslides from Applications. See the release notes for first-launch help."
}

# Keep execution last so a truncated download cannot start the installation.
install_release "$@"
