#!/usr/bin/env bash
set -euo pipefail

LEGACY_LABEL="com.resizefinder.agent"
LEGACY_PLIST="$HOME/Library/LaunchAgents/$LEGACY_LABEL.plist"
LEGACY_SUPPORT="$HOME/Library/Application Support/ResizeFinder"
LEGACY_LOGS="$HOME/Library/Logs/ResizeFinder"
CONFIG_DIR="$HOME/.config/resize-finder"
USER_UID="$(id -u)"
PURGE_CONFIG=false

if [ "${1:-}" = "--purge-config" ]; then
    PURGE_CONFIG=true
fi

pkill -x resize-finder >/dev/null 2>&1 || true

if launchctl print "gui/$USER_UID/$LEGACY_LABEL" >/dev/null 2>&1; then
    echo "Unloading legacy LaunchAgent ($LEGACY_LABEL)..."
    launchctl bootout "gui/$USER_UID/$LEGACY_LABEL" || true
fi

for path in \
    "/Applications/Resize Finder.app" \
    "$HOME/Applications/Resize Finder.app" \
    "/Applications/ResizeFinder.app" \
    "$HOME/Applications/ResizeFinder.app" \
    "$LEGACY_PLIST" \
    "$LEGACY_SUPPORT" \
    "$LEGACY_LOGS"
do
    if [ -e "$path" ]; then
        echo "Removing $path..."
        rm -rf "$path"
    fi
done

if [ "$PURGE_CONFIG" = "true" ]; then
    if [ -d "$CONFIG_DIR" ]; then
        echo "Removing $CONFIG_DIR..."
        rm -rf "$CONFIG_DIR"
    fi
    defaults delete com.resizefinder.app >/dev/null 2>&1 || true
else
    echo "Preserved config directory: $CONFIG_DIR (pass --purge-config to remove it too)"
fi

echo "Uninstall complete."
