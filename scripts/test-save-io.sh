#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library MacPad/Models/TextFormat.swift MacPad/Services/EncodingService.swift MacPad/Services/BackgroundWork.swift MacPad/Services/FileSaveService.swift MacPadTests/SaveIOAssertions.swift -o .build/save-io-smoke
.build/save-io-smoke
