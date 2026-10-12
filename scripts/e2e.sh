#!/usr/bin/env bash
# Runs the end-to-end placement tests: a helper app opens real windows on the main display and
# Better Stage's placement code moves them through Accessibility. The terminal running this needs
# Accessibility permission. The helper is an accessory app, so a running Better Stage ignores it.
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

BETTERSTAGE_E2E=1 swift test --filter BetterStageE2ETests "$@"
