#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="ResizeFinder.app"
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

# Quit running instance before replacing bundle
pkill -x resize-finder >/dev/null 2>&1 || true
sleep 0.2

echo "Installing $APP_NAME to $INSTALLED_APP..."
rm -rf "$INSTALLED_APP"
cp -R "$ROOT_DIR/dist/$APP_NAME" "$INSTALLED_APP"

if [ "$OPEN_AFTER_INSTALL" = "true" ]; then
    echo "Launching $INSTALLED_APP..."
    open "$INSTALLED_APP"
fi

cat <<EOF

Installation complete!
  App: $INSTALLED_APP

In the onboarding window:
  1. Click '立即授权' to grant Accessibility permission
  2. Pick your preferred default Finder window size
  3. Click '完成并转入后台运行' (enables Launch at Login automatically)

To reopen settings later, simply open ResizeFinder from Applications or Spotlight.
EOF
