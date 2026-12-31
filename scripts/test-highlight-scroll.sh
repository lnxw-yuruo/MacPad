#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
source scripts/syntax-flags.sh
prepare_syntax
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache "${SYNTAX_FLAGS[@]}" -parse-as-library MacPad/Models/RegionTheme.swift MacPad/Editor/SyntaxTheme.swift MacPad/Editor/SyntaxParser.swift MacPad/Editor/SyntaxHighlightEngine.swift MacPadTests/HighlightScrollSmoke.swift -o .build/highlight-scroll-smoke
.build/highlight-scroll-smoke
