#!/bin/sh
set -eu

BLOOD="${BLOOD:-$HOME/.blood/bin/blood}"
APP_DIR="${STAGE_DIR:-.}/bloodslides.app"
VERSION="${VERSION:-0.1.0}"

"$BLOOD" build bloodslides.main --release --opt z --lto full -o "${STAGE_DIR:-.}/bloodslides"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "${STAGE_DIR:-.}/bloodslides" "$APP_DIR/Contents/MacOS/bloodslides"
if command -v afconvert >/dev/null 2>&1; then
    afconvert -f m4af -d aac -b 192000 assets/slide.wav "$APP_DIR/Contents/Resources/slide.m4a"
else
    cp assets/slide.wav "$APP_DIR/Contents/Resources/"
fi

# Render the same artwork for Finder, Dock, and Retina displays.
icon_tmp=$(mktemp -d)
trap 'rm -rf "$icon_tmp"' EXIT
iconset="$icon_tmp/bloodslides.iconset"
mkdir "$iconset"
sips -s format png assets/icon.svg --out "$icon_tmp/source.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -Z "$size" "$icon_tmp/source.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -Z "$((size * 2))" "$icon_tmp/source.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$APP_DIR/Contents/Resources/bloodslides.icns"

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>bloodslides</string>
    <key>CFBundleDisplayName</key>
    <string>bloodslides</string>
    <key>CFBundleIconFile</key>
    <string>bloodslides.icns</string>
    <key>CFBundleIdentifier</key>
    <string>com.bloodslides.app</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleExecutable</key>
    <string>bloodslides</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

SIGN_ID="${BLOODSLIDES_SIGN_IDENTITY:-}"
if [ -z "$SIGN_ID" ]; then
    SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application/{print $2; exit}')
fi
if [ -z "$SIGN_ID" ]; then
    SIGN_ID=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/{print $2; exit}')
fi
if [ -z "$SIGN_ID" ]; then
    SIGN_ID="-"
fi

if [ "$SIGN_ID" = "-" ]; then
    codesign --force --deep --options runtime --sign "-" "$APP_DIR"
else
    codesign --force --deep --options runtime --timestamp --sign "$SIGN_ID" "$APP_DIR"
fi
echo "Signed $APP_DIR with: $SIGN_ID"
echo "Built $APP_DIR (run with: open $APP_DIR)"
