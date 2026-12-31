#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${TMPDIR:-/tmp}/macpad-menu-localization-tests"
mkdir -p "$BUILD_DIR/MenuLocalization.app/Contents/MacOS" "$BUILD_DIR/MenuLocalization.app/Contents/Resources"
for language in MacPad/Resources/*.lproj; do cp -R "$language" "$BUILD_DIR/MenuLocalization.app/Contents/Resources/"; done
sources=(MacPad/Services/Localization.swift MacPadTests/MenuLocalizationSmoke.swift)
flags=()
if [ -f MacPad/Services/MenuLocalization.swift ]; then
    sources+=(MacPad/Services/MenuLocalization.swift)
    if [ "${MACPAD_MENU_TEST_BASELINE:-0}" != "1" ]; then flags+=(-D MENU_LOCALIZATION_IMPLEMENTED); fi
fi
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$BUILD_DIR/module-cache" "${flags[@]}" "${sources[@]}" -o "$BUILD_DIR/MenuLocalization.app/Contents/MacOS/MenuLocalization"
"$BUILD_DIR/MenuLocalization.app/Contents/MacOS/MenuLocalization"
# Exercise the actual system-language branch in isolated processes.
for locale in de-DE de-AT de-CH; do
    "$BUILD_DIR/MenuLocalization.app/Contents/MacOS/MenuLocalization" -AppleLanguages "($locale)"
done
