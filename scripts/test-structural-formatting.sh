#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library \
 MacPad/Models/TextFormat.swift MacPad/Services/TextTools.swift MacPad/Models/StructuralFormatting.swift \
 MacPadTests/StructuralFormattingSmoke.swift -o .build/structural-formatting-smoke
.build/structural-formatting-smoke
