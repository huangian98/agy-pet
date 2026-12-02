#!/bin/sh
set -eu

PORT="${AGY_PET_PORT:-47291}"
PAYLOAD="$(cat)"

curl -sS -X POST "http://127.0.0.1:${PORT}/hook" \
  -H "Content-Type: application/json" \
  --connect-timeout 0.1 \
  --max-time 0.25 \
  -d "$PAYLOAD" >/dev/null 2>&1 || true

case "$PAYLOAD" in
  *'"hookEventName":"Stop"'*|*'"hookEventName": "Stop"'*)
    printf '{"decision":"stop"}\n'
    ;;
  *)
    printf '{}\n'
    ;;
esac
