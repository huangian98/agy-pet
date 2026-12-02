#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ ! -x "$ROOT_DIR/build/AgyPet" ]; then
  "$ROOT_DIR/build.sh"
fi

exec "$ROOT_DIR/build/AgyPet"
