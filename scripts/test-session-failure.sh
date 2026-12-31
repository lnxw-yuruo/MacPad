#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
source scripts/syntax-flags.sh
prepare_syntax "$(uname -m)"
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library \
 MacPad/App/AppState.swift MacPad/App/WindowGeometry.swift MacPad/Views/FindReplaceView.swift MacPad/Views/FindPanelController.swift MacPad/Models/*.swift MacPad/Services/*.swift MacPad/Editor/*.swift MacPadTests/SessionFailureSmoke.swift -o .build/session-failure-smoke
for mode in --closed-tab --overscroll; do
 MACPAD_TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/macpad-session-failure.XXXXXX")" .build/session-failure-smoke "$mode"
done
