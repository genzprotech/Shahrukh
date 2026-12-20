#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [ -f ".env.local" ]; then
  set -a
  source ".env.local"
  set +a
fi

echo "Starting Firebase emulators (restoring from .local_emulator_data)..."
firebase emulators:start \
  --project memco-erp-local \
  --config firebase.local.json \
  --import=.local_emulator_data \
  --export-on-exit=.local_emulator_data &
EMU_PID=$!

cleanup() {
  echo "Stopping local ERP services..."
  kill "$EMU_PID" 2>/dev/null || true
  wait "$EMU_PID" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

echo "Waiting for Firestore emulator (127.0.0.1:8085)..."
for i in $(seq 1 30); do
  if nc -z 127.0.0.1 8085 2>/dev/null; then
    break
  fi
  sleep 1
done

echo "Starting Flutter web frontend on http://localhost:8080..."
python3 -m http.server 8080 --directory build/web
