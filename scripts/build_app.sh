#!/bin/sh
set -eu

BLOOD="${BLOOD:-$HOME/.blood/bin/blood}"
APP_DIR="bloodslides.app"

"$BLOOD" build bloodslides.main -o ./bloodslides

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp ./bloodslides "$APP_DIR/Contents/MacOS/bloodslides"

cat > "$APP_DIR/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>bloodslides</string>
    <key>CFBundleDisplayName</key>
    <string>bloodslides</string>
    <key>CFBundleIdentifier</key>
    <string>com.bloodslides.app</string>
    <key>CFBundleVersion</key>
    <string>0.1.0</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleExecutable</key>
    <string>bloodslides</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$APP_DIR"
echo "Built $APP_DIR (run with: open $APP_DIR)"
