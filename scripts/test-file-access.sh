#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path .build/module-cache -parse-as-library MacPad/Services/FileAccessService.swift MacPad/Services/SessionContainerMigration.swift MacPad/Services/SessionService.swift MacPad/Services/SessionJournal.swift MacPad/Services/SessionEmergencyStore.swift MacPad/Models/TextFormat.swift MacPad/Models/WorkspaceNode.swift MacPad/Services/FileManagementService.swift MacPad/Services/WorkspaceService.swift MacPadTests/FileAccessSmoke.swift -o .build/file-access-smoke
.build/file-access-smoke
