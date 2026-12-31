#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
arch="${1:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) echo "Unsupported architecture $arch" >&2; exit 1;; esac
out=".build/syntax-$arch"
mkdir -p "$out"
if [ "${MACPAD_SYNTAX_LOCK_HELD:-}" != "$arch" ]; then
 exec python3 scripts/syntax-build-lock.py "$arch"
fi
python3 scripts/syntax-sources.py "$out"
# An input stamp avoids recompiling generated grammar tables for every smoke test.
stamp="$out/inputs.sha256"
shasum -a 256 scripts/build-syntax.sh scripts/syntax-build-lock.py scripts/syntax-sources.py Vendor/MacPadSyntax/*.c Vendor/MacPadSyntax/*.h "$out/SyntaxLanguages.h" $(find Vendor/tree-sitter/lib Vendor/grammars -type f | sort) > "$out/inputs.next"
if [ -f "$out/libMacPadSyntax.a" ] && cmp -s "$stamp" "$out/inputs.next"; then exit 0; fi
objects=()
index=0
while IFS= read -r source; do
 object="$out/source-$index.o"
 xcrun clang -std=c11 -O2 -DNDEBUG -target "$arch-apple-macosx13.0" -I Vendor/tree-sitter/lib/include -I Vendor/tree-sitter/lib/src -I "$(dirname "$source")" -I Vendor/MacPadSyntax -I "$out" -c "$source" -o "$object"
 objects+=("$object")
 index=$((index + 1))
done < "$out/sources.txt"
xcrun libtool -static -o "$out/libMacPadSyntax.next.a" "${objects[@]}"
mv "$out/libMacPadSyntax.next.a" "$out/libMacPadSyntax.a"
mv "$out/inputs.next" "$stamp"
