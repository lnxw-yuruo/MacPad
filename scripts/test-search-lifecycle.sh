#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
source scripts/syntax-flags.sh
prepare_syntax "$(uname -m)"
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library \
 MacPad/App/AppState.swift MacPad/App/WindowGeometry.swift MacPad/Views/FindReplaceView.swift MacPad/Views/FindPanelController.swift MacPad/Models/*.swift MacPad/Services/*.swift MacPad/Editor/*.swift MacPadTests/SearchLifecycleSmoke.swift -o .build/search-lifecycle-smoke
if [[ "${1:-}" == "--build-only" ]]; then exit 0; fi
python3 - <<'PYRUN'
from pathlib import Path
import os, subprocess, tempfile
with tempfile.TemporaryDirectory(prefix='macpad-search-lifecycle-') as root:
    env = dict(os.environ, MACPAD_TEST_ROOT=root)
    result = subprocess.run([str(Path('.build/search-lifecycle-smoke').resolve())], env=env, timeout=20)
    raise SystemExit(result.returncode)
PYRUN
