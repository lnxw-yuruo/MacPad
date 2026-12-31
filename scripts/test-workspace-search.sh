#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${TMPDIR:-/tmp}/macpad-workspace-tests"
mkdir -p "$BUILD_DIR"
xcrun swiftc -D WORKSPACE_STANDALONE -swift-version 5 -module-cache-path "$BUILD_DIR/module-cache" -o "$BUILD_DIR/workspace-tests" \
  MacPad/Models/TextFormat.swift MacPad/Models/SearchOptions.swift \
  MacPad/Services/EncodingService.swift MacPad/Services/SearchService.swift \
  MacPad/Services/DirectorySearchService.swift MacPad/Services/WorkspaceSearchService.swift MacPadTests/WorkspaceSearchAssertions.swift
"$BUILD_DIR/workspace-tests"
