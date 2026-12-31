#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library \
 MacPad/Services/UpdateInstallPreparation.swift MacPad/Services/UpdateInstallChoiceBridge.swift MacPadTests/UpdateChoiceSmoke.swift -o .build/update-choice-smoke
.build/update-choice-smoke
source scripts/syntax-flags.sh
prepare_syntax "$(uname -m)"
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library \
 MacPad/App/AppState.swift MacPad/App/WindowGeometry.swift MacPad/Views/FindReplaceView.swift MacPad/Views/FindPanelController.swift MacPad/Models/*.swift MacPad/Services/*.swift MacPad/Editor/*.swift MacPadTests/UpdateSmoke.swift -o .build/update-smoke
MACPAD_TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/macpad-updates.XXXXXX")" .build/update-smoke
