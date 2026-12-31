#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
source scripts/syntax-flags.sh
prepare_syntax "$(uname -m)"
sources=()
while IFS= read -r path; do
 if [ "$path" != MacPad/App/MacPadApp.swift ]; then sources+=("$path"); fi
done < <(find MacPad -name '*.swift' -type f | sort)
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library "${sources[@]}" MacPadTests/ColorPanelSmoke.swift -o .build/color-panel-smoke
python3 - <<'PY'
import os,pathlib,subprocess,tempfile
root=tempfile.mkdtemp(prefix='macpad-color-panel-')
try:
 subprocess.run([str(pathlib.Path('.build/color-panel-smoke').resolve())],env={**os.environ,'MACPAD_TEST_ROOT':root},timeout=20,check=True)
except subprocess.TimeoutExpired:
 raise SystemExit('FAIL color panel feedback blocks the main run loop (20s watchdog)')
PY
