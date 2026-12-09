#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ResizeFinder.app"
BUNDLE_ID="com.resizefinder.app"
LEGACY_LABEL="com.resizefinder.agent"
LEGACY_PLIST="$HOME/Library/LaunchAgents/$LEGACY_LABEL.plist"
USER_UID="$(id -u)"
OPEN_AFTER_INSTALL=true

if [ "${1:-}" = "--no-open" ]; then
    OPEN_AFTER_INSTALL=false
fi

"$ROOT_DIR/scripts/build-app.sh"

# Remove legacy LaunchAgent if previously installed
if launchctl print "gui/$USER_UID/$LEGACY_LABEL" >/dev/null 2>&1; then
    echo "Unloading legacy LaunchAgent ($LEGACY_LABEL)..."
    launchctl bootout "gui/$USER_UID/$LEGACY_LABEL" || true
fi
if [ -f "$LEGACY_PLIST" ]; then
    rm -f "$LEGACY_PLIST"
fi

# Prefer /Applications, fallback to ~/Applications if not writable
if [ -w "/Applications" ]; then
    TARGET_DIR="/Applications"
else
    TARGET_DIR="$HOME/Applications"
    mkdir -p "$TARGET_DIR"
fi

INSTALLED_APP="$TARGET_DIR/$APP_NAME"
NEW_APP="$ROOT_DIR/dist/$APP_NAME"

get_designated_req() {
    if [ -d "$1" ] && command -v codesign >/dev/null 2>&1; then
        codesign -d -r - "$1" 2>&1 | grep '^designated =>' || true
    fi
}

OLD_REQ="$(get_designated_req "$INSTALLED_APP")"
NEW_REQ="$(get_designated_req "$NEW_APP")"

# Quit running instance before replacing bundle
pkill -x resize-finder >/dev/null 2>&1 || true
sleep 0.2

echo "Installing $APP_NAME to $INSTALLED_APP..."
rm -rf "$INSTALLED_APP"
ditto "$NEW_APP" "$INSTALLED_APP"

# Only reset TCC Accessibility when signature is ad-hoc (cdhash-bound) or signing identity changed.
# When signed with a stable certificate and unchanged requirement, macOS preserves permission automatically!
NEED_TCC_RESET=false
case "$NEW_REQ" in
    *cdhash*)
        NEED_TCC_RESET=true
        echo "Ad-hoc signature detected: clearing stale Accessibility entry so you don't have to remove it manually."
        ;;
    *)
        if [ -n "$OLD_REQ" ] && [ "$OLD_REQ" != "$NEW_REQ" ]; then
            NEED_TCC_RESET=true
            echo "Code-signing identity upgraded to a stable certificate: clearing previous ad-hoc Accessibility entry once."
            echo "After re-granting permission this time, future reinstalls will keep Accessibility permission automatically."
        else
            echo "Stable code signature unchanged: existing Accessibility permission will be preserved."
        fi
        ;;
esac

if [ "$NEED_TCC_RESET" = "true" ] && command -v tccutil >/dev/null 2>&1; then
    tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
    tccutil reset Accessibility "$LEGACY_LABEL" >/dev/null 2>&1 || true
fi

if [ "$OPEN_AFTER_INSTALL" = "true" ]; then
    echo "Launching $INSTALLED_APP..."
    open "$INSTALLED_APP"
fi

cat <<EOF

Installation complete!
  App: $INSTALLED_APP
EOF
