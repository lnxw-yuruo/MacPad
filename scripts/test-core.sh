#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${TMPDIR:-/tmp}/macpad-core-tests"
mkdir -p "$BUILD_DIR"
xcrun swiftc -module-cache-path "$BUILD_DIR/module-cache" -D CORE_STANDALONE -o "$BUILD_DIR/core-tests" \
  MacPad/Models/TextFormat.swift MacPad/Models/SearchOptions.swift \
  MacPad/Services/EncodingService.swift MacPad/Services/FileService.swift \
  MacPad/Services/SearchService.swift MacPad/Services/SessionService.swift \
  MacPad/Services/TextTools.swift MacPadTests/CoreAssertions.swift
"$BUILD_DIR/core-tests"
