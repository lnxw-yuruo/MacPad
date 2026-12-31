# Sparkle 2.10.1

MacPad's direct distribution uses the official Sparkle framework and release tools
from https://github.com/sparkle-project/Sparkle. SOURCES.json pins the release
archive and SHA-256. The upstream LICENSE is retained verbatim, including the
external licenses for bsdiff, sais-lite, Ed25519 and SUSignatureVerifier.

No framework or tool binaries are vendored. scripts/prepare-sparkle.py verifies
the official archive before preparing .build/sparkle/2.10.1 and checks cached
files against that archive on every run. Set SPARKLE_ARCHIVE or pass --archive
for offline builds. Keep the verified archive available for cache validation.
A rejected cache requires explicit removal before preparing it again.
The framework and tools are unmodified; the App Store build does not link them.
