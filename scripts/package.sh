#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Packaging always validates and compiles the current sources first.
bash scripts/build.sh
mkdir -p .build
staging="$(mktemp -d .build/package.XXXXXX)"
trap 'rm -rf "$staging"' EXIT
ditto dist/MacPad.app "$staging/MacPad.app"
ln -s /Applications "$staging/Applications"
hdiutil create -volname MacPad -srcfolder "$staging" -format UDZO -ov dist/MacPad.dmg
printf '%s\n' "$PWD/dist/MacPad.dmg"
