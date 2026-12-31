#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -O -target "${MACPAD_TARGET:-arm64-apple-macosx13.0}" -module-cache-path .build/module-cache -parse-as-library MacPad/Models/RegionTheme.swift MacPad/Editor/SyntaxTheme.swift MacPad/Services/MappedLogFile.swift MacPad/Editor/VirtualLogView.swift MacPadTests/MappedLogSmoke.swift -o .build/mapped-log-smoke
.build/mapped-log-smoke "$@"
