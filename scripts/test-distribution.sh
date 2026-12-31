#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
build="${TMPDIR:-/tmp}/macpad-distribution-tests"
mkdir -p "$build/module-cache"
sources=(MacPad/Models/DistributionChannel.swift MacPadTests/DistributionChannelSmoke.swift)
for channel in development mas direct update-qa; do
  flags=()
  if [ "$channel" = update-qa ]; then flags=(-D MACPAD_UPDATE_QA); fi
  if [ "$channel" = mas ]; then flags=(-D MACPAD_APP_STORE); fi
  if [ "$channel" = direct ]; then flags=(-D MACPAD_DIRECT); fi
  xcrun swiftc -swift-version 5 -module-cache-path "$build/module-cache" -parse-as-library "${flags[@]}" "${sources[@]}" -o "$build/$channel"
  "$build/$channel"
done
if xcrun swiftc -swift-version 5 -D MACPAD_APP_STORE -D MACPAD_DIRECT -module-cache-path "$build/module-cache" -parse-as-library "${sources[@]}" -o "$build/invalid" 2> "$build/invalid.log"; then
  printf 'FAIL incompatible channel flags were accepted\n' >&2; exit 1
fi
grep -q 'mutually exclusive' "$build/invalid.log"
printf 'PASS incompatible distribution flags rejected\n'

for conflicting in MACPAD_DIRECT MACPAD_APP_STORE; do
  if xcrun swiftc -swift-version 5 -D MACPAD_UPDATE_QA -D "$conflicting" -module-cache-path "$build/module-cache" -typecheck MacPad/Models/DistributionChannel.swift 2> "$build/invalid-qa.log"; then
    printf 'FAIL incompatible QA flags were accepted\n' >&2; exit 1
  fi
  grep -q 'mutually exclusive' "$build/invalid-qa.log"
done
printf 'PASS QA compile isolation\n'
