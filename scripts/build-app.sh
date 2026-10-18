#!/usr/bin/env bash
# Builds dist/Better Stage.app (release) and signs it.
# Accessibility and Screen Recording grants are tied to the signature: with ad-hoc signing
# macOS asks again after every rebuild. A stable certificate keeps the grants: SIGN_IDENTITY
# names one from `security find-identity -p codesigning -v`; without it the first Apple
# Development certificate is used, and ad-hoc signing only when there is none.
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

IDENTITY="${SIGN_IDENTITY:-$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/ { print $2; exit }')}"
codesign --force --sign "${IDENTITY:--}" --options runtime "$APP"
echo "Signed with ${IDENTITY:-ad-hoc}"
echo "Built $APP"
