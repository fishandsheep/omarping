#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "[1/3] Running unit & safety regression tests..."
node --test "$ROOT_DIR/tests/rankings-model.test.mjs"

echo "[2/3] Validating Omarchy plugin manifest..."
omarchy plugin validate "$ROOT_DIR"

echo "[3/3] Restarting omarchy-shell to flush QML/JS cache..."
omarchy-restart-shell
echo "Done! io.github.fishandsheep.omarping is live."
