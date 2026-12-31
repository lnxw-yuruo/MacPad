#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
mkdir -p .build/region-layout-smoke.app/Contents/MacOS .build/region-layout-smoke.app/Contents/Resources
for language in MacPad/Resources/*.lproj; do cp -R "$language" .build/region-layout-smoke.app/Contents/Resources/; done
source scripts/syntax-flags.sh
prepare_syntax "$(uname -m)"
sources=()
while IFS= read -r path; do
 if [ "$path" != MacPad/App/MacPadApp.swift ]; then sources+=("$path"); fi
done < <(find MacPad -name '*.swift' -type f | sort)
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library "${sources[@]}" MacPadTests/RegionLayoutSmoke.swift -o .build/region-layout-smoke.app/Contents/MacOS/RegionLayoutSmoke
MACPAD_TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/macpad-region-layout.XXXXXX")" .build/region-layout-smoke.app/Contents/MacOS/RegionLayoutSmoke
