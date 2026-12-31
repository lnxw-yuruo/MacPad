#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library \
 MacPad/Models/RegionTheme.swift MacPad/Models/FileComparison.swift MacPad/Models/ComparisonDifferencePalette.swift \
 MacPad/Editor/SyntaxTheme.swift MacPadTests/ComparisonColorSmoke.swift -o .build/comparison-color-smoke
python3 - <<'PYTEST'
import subprocess
subprocess.run(['.build/comparison-color-smoke'], check=True, timeout=15)
PYTEST
