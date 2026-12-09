#!/usr/bin/env bash
set -euo pipefail

LABEL="com.resizefinder.agent"
INSTALL_ROOT="$HOME/Library/Application Support/ResizeFinder"
CONFIG_DIR="$HOME/.config/resize-finder"
LOG_DIR="$HOME/Library/Logs/ResizeFinder"
PLIST_PATH="$HOME/Library/LaunchAgents/$LABEL.plist"
USER_UID="$(id -u)"
PURGE_CONFIG=false

if [[ "${1:-}" == "--purge-config" ]]; then
    PURGE_CONFIG=true
fi

if launchctl print "gui/$USER_UID/$LABEL" >/dev/null 2>&1; then
    echo "Unloading LaunchAgent ($LABEL)..."
    launchctl bootout "gui/$USER_UID/$LABEL" || true
fi

if [[ -f "$PLIST_PATH" ]]; then
    echo "Removing $PLIST_PATH..."
    rm -f "$PLIST_PATH"
fi

if [[ -d "$INSTALL_ROOT" ]]; then
    echo "Removing $INSTALL_ROOT..."
    rm -rf "$INSTALL_ROOT"
fi

if [[ -d "$LOG_DIR" ]]; then
    echo "Removing $LOG_DIR..."
    rm -rf "$LOG_DIR"
fi

if [[ "$PURGE_CONFIG" == "true" ]]; then
    if [[ -d "$CONFIG_DIR" ]]; then
        echo "Removing $CONFIG_DIR..."
        rm -rf "$CONFIG_DIR"
    fi
else
    echo "Preserved config directory: $CONFIG_DIR (pass --purge-config to remove it too)"
fi

echo "Uninstall complete."
