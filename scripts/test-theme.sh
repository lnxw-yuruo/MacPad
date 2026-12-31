#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library MacPad/Editor/SyntaxTheme.swift MacPadTests/ThemePaletteSmoke.swift -o .build/theme-palette-smoke
.build/theme-palette-smoke
