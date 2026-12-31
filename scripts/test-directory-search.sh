#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${TMPDIR:-/tmp}/macpad-directory-tests"
mkdir -p "$BUILD_DIR"
xcrun swiftc -D DIRECTORY_STANDALONE -swift-version 5 -module-cache-path "$BUILD_DIR/module-cache" -o "$BUILD_DIR/directory-tests" \
  MacPad/Models/TextFormat.swift MacPad/Models/SearchOptions.swift \
  MacPad/Services/EncodingService.swift MacPad/Services/SearchService.swift \
  MacPad/Services/DirectorySearchService.swift MacPadTests/DirectorySearchAssertions.swift
"$BUILD_DIR/directory-tests"
