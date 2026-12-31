#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${TMPDIR:-/tmp}/macpad-comparison-tests"
mkdir -p "$BUILD_DIR"
xcrun swiftc -module-cache-path "$BUILD_DIR/module-cache" -D COMPARISON_STANDALONE -o "$BUILD_DIR/comparison-tests" \
  MacPad/Models/FileComparison.swift MacPad/Services/FileComparisonService.swift MacPadTests/FileComparisonAssertions.swift
python3 - "$BUILD_DIR/comparison-tests" <<'PYTEST'
import subprocess,sys
subprocess.run([sys.argv[1]],check=True,timeout=30)
PYTEST
