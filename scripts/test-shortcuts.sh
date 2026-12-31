#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/macpad-shortcuts.XXXXXX")"
trap 'rm -rf "$build_dir"' EXIT
xcrun swiftc -module-cache-path "$build_dir/cache" MacPad/Models/Shortcut.swift MacPad/Services/Localization.swift MacPadTests/ShortcutAssertions.swift -o "$build_dir/tests"
"$build_dir/tests"
