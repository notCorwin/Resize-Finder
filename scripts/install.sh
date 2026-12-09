#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="com.resizefinder.agent"
INSTALL_ROOT="$HOME/Library/Application Support/ResizeFinder"
INSTALLED_APP="$INSTALL_ROOT/ResizeFinder.app"
EXECUTABLE_PATH="$INSTALLED_APP/Contents/MacOS/resize-finder"
CONFIG_DIR="$HOME/.config/resize-finder"
CONFIG_PATH="$CONFIG_DIR/config.json"
LOG_DIR="$HOME/Library/Logs/ResizeFinder"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$LABEL.plist"
TEMPLATE_PATH="$ROOT_DIR/launchagent/$LABEL.plist.template"
USER_UID="$(id -u)"

"$ROOT_DIR/scripts/build-app.sh"

mkdir -p "$INSTALL_ROOT" "$CONFIG_DIR" "$LOG_DIR" "$LAUNCH_AGENTS_DIR"

echo "Installing ResizeFinder.app to $INSTALLED_APP..."
rm -rf "$INSTALLED_APP"
cp -R "$ROOT_DIR/dist/ResizeFinder.app" "$INSTALLED_APP"

if [ ! -f "$CONFIG_PATH" ]; then
    echo "Creating default config at $CONFIG_PATH..."
    cp "$ROOT_DIR/config/config.example.json" "$CONFIG_PATH"
else
    echo "Keeping existing config at $CONFIG_PATH"
fi

echo "Writing LaunchAgent plist to $PLIST_PATH..."
python3 - "$TEMPLATE_PATH" "$PLIST_PATH" "$EXECUTABLE_PATH" "$CONFIG_PATH" "$LOG_DIR" <<'PY'
import sys
template_path, out_path, exe_path, cfg_path, log_dir = sys.argv[1:6]
with open(template_path, "r", encoding="utf-8") as f:
    content = f.read()
content = (
    content
    .replace("__EXECUTABLE_PATH__", exe_path)
    .replace("__CONFIG_PATH__", cfg_path)
    .replace("__LOG_DIR__", log_dir)
)
with open(out_path, "w", encoding="utf-8") as f:
    f.write(content)
PY

if launchctl print "gui/$USER_UID/$LABEL" >/dev/null 2>&1; then
    echo "Unloading existing LaunchAgent..."
    launchctl bootout "gui/$USER_UID/$LABEL" || true
fi

echo "Loading LaunchAgent..."
launchctl bootstrap "gui/$USER_UID" "$PLIST_PATH"
launchctl kickstart -k "gui/$USER_UID/$LABEL" || true

cat <<EOF

Installation complete!

Next step (one-time):
  1. macOS will automatically show an Accessibility prompt for ResizeFinder
     and register it in System Settings -> Privacy & Security -> Accessibility.
  2. Click 'Open System Settings' in the prompt and toggle ResizeFinder ON.
     (No need to browse for the .app; the agent attaches automatically once enabled.)

Useful paths:
  Config: $CONFIG_PATH
  Logs:   $LOG_DIR/resize-finder.log
          $LOG_DIR/resize-finder.err.log
EOF
