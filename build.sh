#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$ROOT_DIR/build/module-cache"

echo "Compiling AgyPet..."
swiftc \
  -O \
  -module-cache-path "$ROOT_DIR/build/module-cache" \
  -framework AppKit \
  -framework WebKit \
  -framework Network \
  "$ROOT_DIR/app/Sources/main.swift" \
  -o "$ROOT_DIR/build/AgyPet"

echo "Compiling AgyPetWatcher..."
swiftc \
  -O \
  -module-cache-path "$ROOT_DIR/build/module-cache" \
  -framework AppKit \
  "$ROOT_DIR/app/Sources/watcher.swift" \
  -o "$ROOT_DIR/build/AgyPetWatcher"

chmod +x "$ROOT_DIR/plugin/hooks/notify-pet.sh"
echo "Built: $ROOT_DIR/build/AgyPet and $ROOT_DIR/build/AgyPetWatcher"
