#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD_DIR="${TMPDIR:-/tmp}/macpad-workspace-tree-tests"
mkdir -p "$BUILD_DIR"
xcrun swiftc -module-cache-path "$BUILD_DIR/module-cache" -o "$BUILD_DIR/tests" \
  MacPad/Models/TextFormat.swift MacPad/Services/SessionService.swift \
  MacPad/Services/FileAccessService.swift MacPad/Services/FileManagementService.swift MacPad/Models/WorkspaceNode.swift MacPad/Services/WorkspaceService.swift \
  MacPadTests/WorkspaceTreeAssertions.swift
python3 - "$BUILD_DIR/tests" <<'PYTHON'
import subprocess, sys
subprocess.run([sys.argv[1]], check=True, timeout=15)
PYTHON
