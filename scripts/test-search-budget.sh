#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -module-cache-path .build/module-cache -parse-as-library MacPad/Models/SearchOptions.swift MacPad/Services/SearchService.swift MacPadTests/SearchBudgetAssertions.swift -o .build/search-budget
python3 - <<'PYRUN'
from pathlib import Path
import subprocess
subprocess.run([str(Path('.build/search-budget').resolve())], check=True, timeout=6)
PYRUN
