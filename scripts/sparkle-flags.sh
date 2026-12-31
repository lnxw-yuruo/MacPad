#!/usr/bin/env bash
# Source this helper; prepare_sparkle populates a Bash array for swiftc.
# SPARKLE_ARCHIVE can point at an offline copy of the pinned official archive.
_SPARKLE_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
prepare_sparkle() {
  SPARKLE_ROOT="$(python3 "$_SPARKLE_SCRIPTS/prepare-sparkle.py" "$@")" || return $?
  SPARKLE_FLAGS=(-F "$SPARKLE_ROOT" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks')
}
