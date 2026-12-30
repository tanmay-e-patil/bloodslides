#!/bin/sh
set -eu
: "${VERSION:?Set VERSION to a stable version, e.g. 0.2.0}"
printf '%s\n' "$VERSION" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' || exit 1
tag="v$VERSION"
repo=tanmay-e-patil/bloodslides
asset="bloodslides-${VERSION}-macos-arm64.dmg"
LOCAL_ONLY=0
if [ "${1:-}" = --unnotarized ]; then
    SIGN_ID=-
    shift
    case "${1:-}" in --draft|'') ;; *) exit 1 ;; esac
else
    SIGN_ID=
fi
[ "$#" -le 1 ] || exit 1
case "${1:-}" in
    --local) LOCAL_ONLY=1; SIGN_ID=- ;;
    --draft|'')
        if [ "$SIGN_ID" != "-" ]; then
            SIGN_ID=$(security find-identity -v -p codesigning | awk '/Developer ID Application/{print $2; exit}')
            : "${SIGN_ID:?Developer ID Application certificate required. Use --local to test.}"
            : "${NOTARY_PROFILE:?Set NOTARY_PROFILE to your notarytool Keychain profile}"
        fi
        gh auth status
        latest=$(gh release view --repo "$repo" --json tagName --jq .tagName)
        node -e 'const parse = v => v.replace(/^v/, "").split(".").map(Number);
          const [a,b] = process.argv.slice(1).map(parse);
          const i = a.findIndex((n,i) => n !== b[i]);
          if (i < 0 || !(a[i] > b[i])) throw Error("Version must exceed latest release")' "$VERSION" "$latest"
        ;;
    *) echo "Usage: VERSION=x.y.z sh scripts/release.sh [--local|[--unnotarized] [--draft]]" >&2; exit 1 ;;
esac
sdk=$(sh scripts/sparkle.sh)
account=com.bloodslides.app
key=$("$sdk/bin/generate_keys" --account "$account" -p)
[ "$key" = 'qmyY7Z7ymHzpHve/jjOh0F9VbtMgjCy1Z/NkhM9yrtY=' ] || { echo "Wrong Sparkle key" >&2; exit 1; }
export LOCAL_ONLY SIGN_ID VERSION WITH_UPDATER=1 BLOODSLIDES_SIGN_IDENTITY="$SIGN_ID"
sh scripts/build_dmg.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
node scripts/release_stats.mjs dist "$VERSION"
update=bloodslides-update.zip
cp "dist/$update" "$tmp/"
notes="$tmp/${update%.zip}.html"
if [ "$SIGN_ID" = "-" ]; then
    cat releases/unnotarized.html > "$notes"
fi
if [ -f "releases/$VERSION.html" ]; then
    cat "releases/$VERSION.html" >> "$notes"
fi
"$sdk/bin/generate_appcast" --account "$account" --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "https://github.com/$repo/releases/download/$tag/" \
    --link "https://github.com/$repo/releases/tag/$tag" "$tmp"
"$sdk/bin/sign_update" --account "$account" --verify "$tmp/appcast.xml"
sig=$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' "$tmp/appcast.xml")
"$sdk/bin/sign_update" --account "$account" --verify "dist/$update" "$sig"
cp "$tmp/appcast.xml" dist/appcast.xml
sh scripts/test_release_site.sh
if [ "$LOCAL_ONLY" = 1 ]; then
    echo "Local only. Verified installer, update, appcast and website metadata"
    exit 0
fi
if [ -f "$notes" ]; then
    set -- --notes-file "$notes" "$@"
else
    set -- --generate-notes "$@"
fi
gh release create "$tag" "dist/$asset" "dist/$update" dist/appcast.xml dist/build-stats.json --repo "$repo" \
    --target "$(git rev-parse HEAD)" --title "bloodslides $VERSION" "$@"
