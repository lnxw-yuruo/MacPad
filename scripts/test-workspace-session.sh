#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library MacPad/Models/TextFormat.swift MacPad/Services/SessionService.swift MacPad/Services/SessionJournal.swift MacPadTests/WorkspaceSessionSmoke.swift -o .build/workspace-session-smoke
.build/workspace-session-smoke
