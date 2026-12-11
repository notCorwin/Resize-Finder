#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Resize Finder.app"
BUNDLE_ID="com.resizefinder.app"
APP_VERSION="${APP_VERSION:-1.0.1}"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/$APP_NAME"
BIN_NAME="resize-finder"

echo "Building release binary..."
mkdir -p "$DIST_DIR"
if [ -n "${BUILD_ARCHS:-}" ]; then
    BUILT_BINS=()
    for arch in $BUILD_ARCHS; do
        echo "  Building arch: $arch..."
        swift build --package-path "$ROOT_DIR" -c release --arch "$arch"
        ARCH_BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release --arch "$arch" --show-bin-path)"
        ARCH_BIN="$ARCH_BIN_DIR/$BIN_NAME"
        if [ ! -x "$ARCH_BIN" ]; then
            echo "Error: expected binary at $ARCH_BIN" >&2
            exit 1
        fi
        BUILT_BINS+=("$ARCH_BIN")
    done

    if [ "${#BUILT_BINS[@]}" -eq 1 ]; then
        BUILT_BIN="${BUILT_BINS[0]}"
    else
        BUILT_BIN="$DIST_DIR/${BIN_NAME}-universal"
        echo "Combining architectures into universal binary..."
        lipo -create "${BUILT_BINS[@]}" -output "$BUILT_BIN"
    fi
else
    swift build --package-path "$ROOT_DIR" -c release
    BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release --show-bin-path)"
    BUILT_BIN="$BIN_DIR/$BIN_NAME"
fi

if [ ! -x "$BUILT_BIN" ]; then
    echo "Error: expected binary at $BUILT_BIN" >&2
    exit 1
fi

echo "Packaging $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BUILT_BIN" "$APP_DIR/Contents/MacOS/$BIN_NAME"
chmod +x "$APP_DIR/Contents/MacOS/$BIN_NAME"
if [ "$BUILT_BIN" = "$DIST_DIR/${BIN_NAME}-universal" ]; then
    rm -f "$BUILT_BIN"
fi

if command -v iconutil >/dev/null 2>&1 && [ -f "$ROOT_DIR/scripts/generate-icon.swift" ]; then
    ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
    rm -rf "$ICONSET_DIR"
    echo "Generating AppIcon.icns..."
    swift "$ROOT_DIR/scripts/generate-icon.swift" "$ICONSET_DIR"
    iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
    rm -rf "$ICONSET_DIR"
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

resolve_signing_identity() {
    if [ -n "${CODESIGN_IDENTITY:-}" ]; then
        printf '%s\n' "$CODESIGN_IDENTITY"
        return 0
    fi

    if ! command -v security >/dev/null 2>&1; then
        printf '%s\n' "-"
        return 0
    fi

    IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    for pattern in "Developer ID Application:" "Apple Development:" "Resize Finder Local Signing" "ResizeFinder Local Signing"; do
        MATCH="$(printf '%s\n' "$IDENTITIES" | grep -F "$pattern" | head -n 1 || true)"
        if [ -n "$MATCH" ]; then
            # Extract the 40-char SHA-1 fingerprint to avoid ambiguous CN matches
            HASH="$(printf '%s\n' "$MATCH" | awk '{print $2}')"
            if [ -n "$HASH" ]; then
                printf '%s\n' "$HASH"
                return 0
            fi
        fi
    done

    printf '%s\n' "-"
}

if command -v codesign >/dev/null 2>&1; then
    SIGN_IDENTITY="$(resolve_signing_identity)"
    if [ "$SIGN_IDENTITY" = "-" ]; then
        echo "Signing $APP_DIR with ad-hoc identity '-' (no stable codesigning certificate found in Keychain)."
    else
        SIGN_LABEL="$(security find-identity -v -p codesigning 2>/dev/null | grep -F "$SIGN_IDENTITY" | head -n 1 | sed -E 's/.*"([^"]+)".*/\1/' || true)"
        echo "Signing $APP_DIR with stable certificate '${SIGN_LABEL:-$SIGN_IDENTITY}'..."
    fi
    codesign --force --deep --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP_DIR"
fi

echo "Done: $APP_DIR"
