#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
arch="$(uname -m)"
bash scripts/build-syntax.sh "$arch"
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -I Vendor/MacPadSyntax -L ".build/syntax-$arch" -lMacPadSyntax -parse-as-library MacPad/Models/RegionTheme.swift MacPad/Editor/SyntaxTheme.swift MacPad/Editor/SyntaxParser.swift MacPad/Editor/SyntaxHighlightEngine.swift MacPadTests/HighlightSmoke.swift -o .build/highlight-smoke
.build/highlight-smoke
