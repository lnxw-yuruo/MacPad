#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library MacPad/Models/RegionTheme.swift MacPad/Editor/SyntaxTheme.swift MacPad/Editor/SelectionHighlightEngine.swift MacPadTests/SelectionHighlightSmoke.swift -o .build/selection-highlight-smoke
.build/selection-highlight-smoke
