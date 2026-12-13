#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${ROOT_DIR}/build/SideStage.app"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    "${ROOT_DIR}/scripts/build_app.sh"
fi

# Stop any stale prior SideStage process cleanly (restores window alphas on SIGTERM, then ensures exit)
killall SideStage 2>/dev/null || true
for _ in 1 2 3 4 5; do
    pgrep -x SideStage >/dev/null 2>&1 || break
    sleep 0.08
done
killall -9 SideStage 2>/dev/null || true
sleep 0.1

echo "==> Launching ${APP_BUNDLE}..."
open -n "${APP_BUNDLE}"
