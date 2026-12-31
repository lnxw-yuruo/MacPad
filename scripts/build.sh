#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache dist
staging="$(mktemp -d .build/build.XXXXXX)"
trap 'rm -rf "$staging"' EXIT
app="$staging/MacPad.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
source scripts/syntax-flags.sh
sources=()
while IFS= read -r path; do sources+=("$path"); done < <(find MacPad -name '*.swift' -type f | sort)
if [ "${#sources[@]}" -eq 0 ]; then printf '%s\n' 'No Swift sources found' >&2; exit 1; fi
if [ -n "${MACPAD_TARGET:-}" ]; then
 prepare_syntax "${MACPAD_TARGET%%-*}"
 xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -O -target "$MACPAD_TARGET" -module-cache-path .build/module-cache -module-name MacPad -parse-as-library "${sources[@]}" -o .build/MacPad-ready
else
 for arch in arm64 x86_64; do
  prepare_syntax "$arch"
  xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -O -target "$arch-apple-macosx13.0" -module-cache-path .build/module-cache -module-name MacPad -parse-as-library "${sources[@]}" -o ".build/MacPad-$arch"
 done
 xcrun lipo -create .build/MacPad-arm64 .build/MacPad-x86_64 -output .build/MacPad-ready
fi
mv .build/MacPad-ready "$app/Contents/MacOS/MacPad"
python3 scripts/prepare-notices.py
cp MacPad/Resources/Info.plist "$app/Contents/Info.plist"
cp MacPad/Resources/PrivacyInfo.xcprivacy "$app/Contents/Resources/"
if [ -f MacPad/Resources/AppIcon.icns ]; then cp MacPad/Resources/AppIcon.icns "$app/Contents/Resources/"; fi
for language in MacPad/Resources/*.lproj; do cp -R "$language" "$app/Contents/Resources/"; done
ditto MacPad/Resources/ThirdPartyNotices "$app/Contents/Resources/ThirdPartyNotices"
# CLI builds are local development artifacts with ad-hoc signing.
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.macpad.editor' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :MacPadDistributionChannel development' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :MacPadPrivacyPolicyURL ""' "$app/Contents/Info.plist"
codesign --force --sign - "$app"
# Only replace the prior artifact after a complete, successfully signed build.
if [ -e dist/MacPad.app ]; then mv dist/MacPad.app "$staging/previous.app"; fi
mv "$app" dist/MacPad.app
printf '%s\n' "$PWD/dist/MacPad.app"
