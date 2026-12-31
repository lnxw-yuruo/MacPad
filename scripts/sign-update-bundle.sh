#!/bin/bash
# Sign each nested code object before its parent. Do not disable Library Validation.
set -euo pipefail
app="${1:?Usage: sign-update-bundle.sh app}"
: "${DEVELOPER_ID_IDENTITY:?Developer ID SHA-1 required}"
: "${DEVELOPMENT_TEAM:?Developer ID team required}"
framework="$app/Contents/Frameworks/Sparkle.framework"
sign() { codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID_IDENTITY" "$1"; }
for nested in Versions/B/Autoupdate Versions/B/XPCServices/Downloader.xpc Versions/B/XPCServices/Installer.xpc Versions/B/Updater.app; do sign "$framework/$nested"; done
sign "$framework"
sign "$app"
codesign --verify --deep --strict "$app"
