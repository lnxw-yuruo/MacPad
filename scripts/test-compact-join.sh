#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -O -module-cache-path .build/module-cache -parse-as-library \
  MacPad/Models/TextFormat.swift MacPad/Services/TextTools.swift \
  MacPadTests/CompactJoinSmoke.swift -o .build/compact-join-smoke
.build/compact-join-smoke
