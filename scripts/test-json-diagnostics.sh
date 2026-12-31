#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -O -module-cache-path .build/module-cache -parse-as-library MacPad/Models/JSONSyntaxValidator.swift MacPadTests/JSONDiagnosticsSmoke.swift -o .build/json-diagnostics-smoke
.build/json-diagnostics-smoke
