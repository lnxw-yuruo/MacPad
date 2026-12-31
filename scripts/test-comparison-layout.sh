#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
source scripts/syntax-flags.sh
prepare_syntax "$(uname -m)"
sources=()
while IFS= read -r path; do
    if [ "$path" != MacPad/App/MacPadApp.swift ]; then sources+=("$path"); fi
done < <(find MacPad -name '*.swift' -type f | sort)
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library "${sources[@]}" MacPadTests/FileComparisonLayoutSmoke.swift -o .build/comparison-layout-smoke
test_root="$(mktemp -d "${TMPDIR:-/tmp}/macpad-comparison-layout.XXXXXX")"
test_app="$test_root/ComparisonLayout.app"
mkdir -p "$test_app/Contents/MacOS" "$test_app/Contents/Resources"
cp .build/comparison-layout-smoke "$test_app/Contents/MacOS/ComparisonLayout"
cp -R MacPad/Resources/*.lproj "$test_app/Contents/Resources/"
cat > "$test_app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>dev.macpad.comparison-layout</string><key>CFBundleExecutable</key><string>ComparisonLayout</string></dict></plist>
PLIST
MACPAD_TEST_ROOT="$test_root" python3 - "$test_app/Contents/MacOS/ComparisonLayout" <<'PYTHON'
import subprocess, sys
subprocess.run([sys.argv[1]], check=True, timeout=120)
PYTHON
