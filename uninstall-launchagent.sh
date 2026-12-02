#!/bin/bash
set -euo pipefail

PLIST_PATH="$HOME/Library/LaunchAgents/com.agy-pet.watcher.plist"
UID_VAL="$(id -u)"

launchctl bootout "gui/$UID_VAL/com.agy-pet.watcher" 2>/dev/null || true
rm -f "$PLIST_PATH"
pkill -x AgyPet 2>/dev/null || true
echo "Uninstalled LaunchAgent: com.agy-pet.watcher"
