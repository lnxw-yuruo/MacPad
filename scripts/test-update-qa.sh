#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/module-cache
for channel in development qa; do
 flags=(); if [ "$channel" = qa ]; then flags=(-D MACPAD_UPDATE_QA); fi
 xcrun swiftc -swift-version 5 -module-cache-path .build/module-cache -parse-as-library "${flags[@]}" MacPad/Models/UpdateConfiguration.swift MacPadTests/UpdateQAConfigurationSmoke.swift -o ".build/update-$channel-config"
 ".build/update-$channel-config"
done
