#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library MacPad/Services/LargeFileSearchRequest.swift MacPad/Services/Localization.swift MacPadTests/LargeFileRequestAssertions.swift -o .build/large-file-request-tests
python3 - <<'PY'
import subprocess
subprocess.run(['.build/large-file-request-tests'], check=True, timeout=15)
PY
