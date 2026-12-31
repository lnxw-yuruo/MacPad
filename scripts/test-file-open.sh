#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -module-cache-path .build/module-cache -parse-as-library MacPad/Models/TextFormat.swift MacPad/Services/EncodingService.swift MacPad/Services/FileOpenService.swift MacPadTests/FileOpenAssertions.swift -o .build/file-open-tests
python3 - <<'PY'
import pathlib,subprocess
subprocess.run([str(pathlib.Path('.build/file-open-tests').resolve())],timeout=15,check=True)
PY
