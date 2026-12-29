#!/bin/sh
set -eu
app=$1
sdk=$(sh scripts/sparkle.sh)
frameworks="$app/Contents/Frameworks"
plist="$app/Contents/Info.plist"
mkdir -p "$frameworks"
ditto "$sdk/Sparkle.framework" "$frameworks/Sparkle.framework"
cp "$sdk/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE"
clang -arch arm64 -mmacosx-version-min=15.0 -Oz -fobjc-arc -dynamiclib \
    -F"$sdk" -framework Sparkle -framework Cocoa -Wl,-rpath,@loader_path \
    -install_name @rpath/Updater.dylib -o "$frameworks/Updater.dylib" native/updater.m

plutil -insert SUPublicEDKey -string 'qmyY7Z7ymHzpHve/jjOh0F9VbtMgjCy1Z/NkhM9yrtY=' "$plist"
plutil -insert SUFeedURL -string 'https://github.com/tanmay-e-patil/bloodslides/releases/latest/download/appcast.xml' "$plist"
plutil -insert SURequireSignedFeed -bool YES "$plist"
plutil -insert SUVerifyUpdateBeforeExtraction -bool YES "$plist"
plutil -insert SUEnableAutomaticChecks -bool YES "$plist"
plutil -insert SUAutomaticallyUpdate -bool YES "$plist"
plutil -insert SUScheduledCheckInterval -integer 3600 "$plist"

sign() {
    if [ "$SIGN_ID" = "-" ]; then
        codesign --force --sign - "$1"
    else
        codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$1"
    fi
}
base="$frameworks/Sparkle.framework/Versions/B"
for child in XPCServices/Downloader.xpc XPCServices/Installer.xpc Autoupdate Updater.app; do
    sign "$base/$child"
done
sign "$frameworks/Sparkle.framework"
sign "$frameworks/Updater.dylib"
sign "$app"
codesign --verify --deep --strict "$app"

if [ "$SIGN_ID" != "-" ]; then
    ditto -c -k --keepParent "$app" "$app.zip"
    xcrun notarytool submit "$app.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    rm "$app.zip"
    spctl --assess --type execute "$app"
fi
