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
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path .build/module-cache -parse-as-library "${sources[@]}" \
  MacPadTests/CompactJoinEditorSmoke.swift -o .build/compact-join-editor-smoke
MACPAD_TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/macpad-compact-join.XXXXXX")" .build/compact-join-editor-smoke
