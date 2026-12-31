#!/bin/bash
# Shared native dependency flags for the app and AppKit smoke entry points.
MACPAD_PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
prepare_syntax() {
 local syntax_arch="${1:-$(uname -m)}"
 bash "$MACPAD_PROJECT_ROOT/scripts/build-syntax.sh" "$syntax_arch"
 SYNTAX_FLAGS=(-I "$MACPAD_PROJECT_ROOT/Vendor/MacPadSyntax" -L "$MACPAD_PROJECT_ROOT/.build/syntax-$syntax_arch" -lMacPadSyntax)
}
