#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ui-smoke
ditto dist/MacPad.app .build/ui-smoke/MacPadQA.app
python3 - <<'PY'
from pathlib import Path
import plistlib
root = Path.cwd()
path = root / '.build/ui-smoke/MacPadQA.app/Contents/Info.plist'
data = plistlib.loads(path.read_bytes())
data['CFBundleIdentifier'] = 'local.macpad.qa'
data['CFBundleName'] = 'MacPad QA'
data['CFBundleDisplayName'] = 'MacPad QA'
data['MacPadTestRoot'] = str(root / '.build/ui-smoke/session')
path.write_bytes(plistlib.dumps(data))
PY
codesign --force --sign - .build/ui-smoke/MacPadQA.app
printf '%s\n' "$PWD/.build/ui-smoke/MacPadQA.app"
