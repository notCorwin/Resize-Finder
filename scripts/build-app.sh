#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Resize Finder.app"
BUNDLE_ID="com.resizefinder.app"
APP_VERSION="${APP_VERSION:-1.0.1}"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME"
BIN_NAME="resize-finder"

TOOLS_DIR="$ROOT_DIR/scripts"
if [[ -f "$ROOT_DIR/../mono" && -f "$ROOT_DIR/../Shared/Build/swift-app.sh" ]]; then
    TOOLS_DIR="$ROOT_DIR/../Shared/Build"
fi
source "$TOOLS_DIR/swift-app.sh"
source "$TOOLS_DIR/macos-sign.sh"

echo "Building $APP_DIR..."
build_swift_app "$ROOT_DIR" "$BIN_NAME" "$APP_DIR" "$BIN_NAME"

if command -v iconutil >/dev/null 2>&1; then
    echo "Generating AppIcon.icns..."
    build_svg_icon "$ROOT_DIR/assets/icon.svg" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_DIR/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Resize Finder</string>
    <key>CFBundleExecutable</key>
    <string>${BIN_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Resize Finder</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>4</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

if command -v codesign >/dev/null 2>&1; then
    SIGN_IDENTITY="$(resolve_codesign_identity \
        "Developer ID Application:" \
        "Apple Development:" \
        "Resize Finder Local Signing" \
        "ResizeFinder Local Signing")"
    if [[ "$SIGN_IDENTITY" == "-" ]]; then
        echo "Signing $APP_DIR with ad-hoc identity '-' (no stable codesigning certificate found in Keychain)."
    else
        echo "Signing $APP_DIR with stable certificate '$(describe_codesign_identity "$SIGN_IDENTITY")'..."
    fi
    sign_app_bundle "$APP_DIR" "$SIGN_IDENTITY" --deep --identifier "$BUNDLE_ID"
fi

echo "Done: $APP_DIR"
