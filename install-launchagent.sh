#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
PLIST_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$PLIST_DIR/com.agy-pet.watcher.plist"
WATCHER_BIN="$ROOT_DIR/build/AgyPetWatcher"

if [ ! -x "$WATCHER_BIN" ] || [ ! -x "$ROOT_DIR/build/AgyPet" ]; then
  "$ROOT_DIR/build.sh"
fi

mkdir -p "$PLIST_DIR"

cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.agy-pet.watcher</string>
  <key>ProgramArguments</key>
  <array>
    <string>$WATCHER_BIN</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>/tmp/agy-pet-watcher.log</string>
  <key>StandardErrorPath</key>
  <string>/tmp/agy-pet-watcher.log</string>
</dict>
</plist>
EOF

UID_VAL="$(id -u)"
launchctl bootout "gui/$UID_VAL/com.agy-pet.watcher" 2>/dev/null || true
launchctl bootstrap "gui/$UID_VAL" "$PLIST_PATH"
echo "Installed and started LaunchAgent: $PLIST_PATH"
