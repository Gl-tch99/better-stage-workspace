#!/usr/bin/env bash
# Builds dist/Better Stage.app (release) and signs it.
# Accessibility and Screen Recording grants are tied to the signature: with ad-hoc signing
# (the default) macOS may ask again after every rebuild. Set SIGN_IDENTITY to a stable
# certificate name from `security find-identity -p codesigning` to keep the grants.
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build -c release --product BetterStage
BIN="$(swift build -c release --show-bin-path)/BetterStage"

APP="dist/Better Stage.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/BetterStage"
cp Support/Info.plist "$APP/Contents/Info.plist"
# Regenerate with `swift scripts/make-icon.swift` after changing the design.
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Localized Info.plist strings, e.g. the Screen Recording prompt.
cp -R Support/*.lproj "$APP/Contents/Resources/"

codesign --force --sign "${SIGN_IDENTITY:--}" --options runtime "$APP"
echo "Built $APP"
