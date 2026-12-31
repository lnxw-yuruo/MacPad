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
xcrun swiftc -swift-version 5 "${SYNTAX_FLAGS[@]}" -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library "${sources[@]}" MacPadTests/OpenOwnershipSmoke.swift -o .build/open-ownership-smoke
if [ "${1:-}" = --build-only ]; then exit 0; fi
python3 - <<'PY'
import os,pathlib,subprocess,tempfile
subprocess.run([str(pathlib.Path('.build/open-ownership-smoke').resolve())],env={**os.environ,'MACPAD_TEST_ROOT':tempfile.mkdtemp(prefix='macpad-open-ownership-')},timeout=35,check=True)
PY
