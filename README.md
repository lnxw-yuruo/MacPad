<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="branding/macpad-lockup-dark@2x.png">
    <img alt="MacPad" src="branding/macpad-lockup-light@2x.png" width="280">
  </picture>
</p>

<p align="center">
  <strong>A fast, native, local-first text, code, and multi-GiB log editor for macOS</strong><br>
  Built with SwiftUI + AppKit · Zero Electron · No Account or Paywall · Zero Telemetry · MIT Open Source
</p>

<p align="center">
  <a href="https://github.com/lnxw-yuruo/MacPad/releases">Releases</a> ·
  <a href="CONTRIBUTING.md">Contributing</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="docs/ARCHITECTURE.md">Architecture</a> ·
  <a href="docs/MAPPED_LOG_TESTS.md">Large-File Benchmarks</a>
</p>

---

**MacPad** is a lightweight, native macOS text and code editor inspired by the speed and muscle-memory ergonomics of Notepad++. It uses SwiftUI for window chrome and preferences, native AppKit / TextKit for text editing, side-by-side diffing, and virtualized log scrolling, and a statically linked, version-pinned Tree-sitter runtime for syntax highlighting.

Supports both Apple Silicon (`arm64`) and Intel (`x86_64`) Macs running **macOS 13.0 or later**. Completely free and open source under the [MIT License](LICENSE).

## Key Features

- **Scratchpad Tabs & Crash-Safe Session Recovery**: New untitled tabs automatically reuse the lowest available number (`new 1`, `new 2`, …). Edits stream to a checksummed write-ahead journal (WAL) with dual rotating snapshots and per-instance emergency recovery backups. Quit normally without saving files—your unsaved drafts, syntax language, carets, selections, and scroll positions restore automatically on next launch.
- **Multi-GiB Read-Only Virtual Log Viewer**: Files larger than `8 MiB` open in a dedicated virtual log viewer backed by APFS `clonefile` copy-on-write snapshots and bounded `8 MiB` `mmap` windows (with automatic change-checked `pread` fallback on non-APFS volumes) to prevent truncation `SIGBUS` crashes. Opens 1 GiB and 2 GiB UTF-8 logs in ~3 ms with background line indexing and streaming KMP exact search and count.
- **Editable Side-by-Side Diff & Block Merge**: Bounded Myers diffing with line-similarity pairing and grapheme-level inline highlights. Edit either side directly in the comparison window with live sync back to open tabs, 15-language syntax highlighting, structural formatting, a full-document overview minimap, and per-hunk undoable merging.
- **Power Text Editing, Column Mode & Table Alignment**:
  - `Option`-drag rectangular column selection, `Command–Option`-click multiple carets, column insertion, and sequential numbering (with CJK, Emoji, and Tab display-width handling).
  - Line operations: duplicate, move up/down, join, compact join (strip all Unicode whitespace in selection or document), remove blank lines, remove duplicates, and sort lines.
  - **Excel / TSV Table Alignment**: Automatically aligns tab-separated columns using native TextKit tab stops without mutating underlying text bytes, plus one-click *Paste as New Columns on Right* with single-step undo.
- **15-Language Native Syntax Highlighting & Live JSON Diagnostics**: Statically linked Tree-sitter C runtime and 15 grammars (Java, JavaScript, TypeScript, Python, SQL, JSON, XML, HTML, CSS, YAML, Markdown, Shell, Properties, Go, Swift) with zero external parser processes or network downloads. Live background JSON validation underlines the first syntax error and jumps to its exact line and column from the status bar.
- **Floating Find, Regex Replace & Safe Folder Replacement**: Non-modal floating panel across the current document, all open tabs, or a folder. Includes a 2-second cancellable regex execution budget, preview-before-write folder replacement, external modification revalidation, and encoding/BOM preservation.
- **Per-Region Color Customization & Localization**: VS Code Dark+ / Light+ inspired syntax palettes, independent background colors for sidebar, toolbar/tabs, and editor, customizable diff colors, and separate highlight colors for selected text vs. matching occurrences. Built-in UI localizations for English, German, Japanese, and Simplified Chinese.

## Download & Installation

Prebuilt universal binaries (`arm64` + `x86_64`, macOS 13.0+) are available on the [**GitHub Releases**](https://github.com/lnxw-yuruo/MacPad/releases) page:

1. Download `MacPad-<version>-Universal.dmg` (or `.zip`), open it, and drag **MacPad.app** into `/Applications`.
2. Community release artifacts use open-source ad-hoc code signing. On first launch after downloading from a browser, clear the macOS quarantine attribute (or allow it in *System Settings → Privacy & Security → Open Anyway*):
   ```sh
   xattr -cr /Applications/MacPad.app
   ```

## Building from Source

### Prerequisites

- macOS 13.0 or later
- Full Xcode **or** Xcode Command Line Tools (`xcode-select --install`)
- Python 3 (standard library only, used for project generation, third-party notices, and string table generation)

All vendored C dependencies (`Vendor/tree-sitter` and 15 language grammars) are checked into the repository at pinned versions—building requires **no network access**.

### Option 1: Command-Line Build (Command Line Tools Only)

Builds a universal (`arm64` + `x86_64`) app bundle at `dist/MacPad.app` (the first run compiles and caches the static Tree-sitter C libraries):

```sh
bash scripts/build.sh
```

For faster local iteration, target your native architecture only (e.g., Apple Silicon):

```sh
MACPAD_TARGET=arm64-apple-macosx13.0 bash scripts/build.sh
open dist/MacPad.app
```

Package a distributable `.dmg` disk image (`dist/MacPad.dmg`):

```sh
bash scripts/package.sh
```

### Option 2: Xcode Build & Test

Open `MacPad.xcodeproj` and run the shared `MacPad` scheme, or build from the terminal:

```sh
xcodebuild -project MacPad.xcodeproj -scheme MacPad -configuration Debug build
xcodebuild -project MacPad.xcodeproj -scheme MacPad -destination 'platform=macOS' test
```

Whenever you add or remove `.swift` files, regenerate `MacPad.xcodeproj` deterministically:

```sh
python3 scripts/generate-project.py
```

## Running Tests

All test runners isolate session data under temporary `MACPAD_TEST_ROOT` directories and never touch your personal drafts or preferences:

```sh
# Full native smoke & regression suite (persistence fault injection, editor, diff, search, syntax, i18n)
bash scripts/test-all.sh

# Large-file virtual log benchmarks (offscreen UI smoke, 1 GiB, and 2 GiB fixtures)
bash scripts/test-mapped.sh --ui-smoke
bash scripts/test-mapped.sh --gib=1
bash scripts/test-mapped.sh --gib=2
```

## Default Keyboard Shortcuts

| Action | Shortcut |
|---|---|
| New / Open / Open Folder | `Cmd+N` / `Cmd+O` / `Shift+Cmd+O` |
| Save / Save As / Save All | `Cmd+S` / `Shift+Cmd+S` / `Opt+Cmd+S` |
| Close Tab | `Cmd+W` |
| Compare Files | `Shift+Cmd+C` |
| Find, Replace and Count | `Cmd+F` |
| Find Next / Find Previous | `Cmd+G` / `Shift+Cmd+G` |
| Go to Line | `Cmd+L` |
| Duplicate Line | `Cmd+D` (or `Ctrl+D`) |
| Move Line Up / Down | `Ctrl+Shift+Up` / `Ctrl+Shift+Down` |
| Join Lines | `Cmd+J` |
| Next / Previous Tab | `Ctrl+Tab` / `Ctrl+Shift+Tab` |
| Toggle Workspace Sidebar | `Ctrl+Cmd+S` |
| Rectangular Selection / Add Caret | `Opt+Drag` / `Opt+Cmd+Click` |

## Repository Structure

```text
MacPad/
├── MacPad/
│   ├── App/          # Entry point, menu commands, app state coordination, window geometry
│   ├── Editor/       # AppKit NSTextView editor, line numbers, syntax engine, tabular layout, virtual log view
│   ├── Models/       # Document snapshots, encodings, JSON validator, formatters, diff & theme models
│   ├── Services/     # Checksummed WAL session journal, emergency recovery, file bookmarks, search & diff
│   ├── Views/        # Main window, workspace sidebar, floating find panel, side-by-side diff, settings
│   └── Resources/    # AppIcon, Localizable.strings (4 locales), PrivacyInfo.xcprivacy, third-party notices
├── Vendor/           # Version-pinned Tree-sitter C runtime, 15 language grammars, MacPadSyntax bridge
├── MacPadTests/      # Native Foundation / AppKit smoke tests and XCTest contract suites
├── MacPadUITests/    # XCUITest UI automation tests
├── branding/         # Master icon artwork, iconset, and light/dark SVG/PNG brand lockups
├── scripts/          # Build, DMG packaging, project generator, localization generator, and test runners
└── docs/             # Architecture overview and large-file virtual log benchmark documentation
```

## Privacy & Local Storage

- **100% Local**: Documents, unsaved drafts, recent file lists, security-scoped bookmarks, and settings stay on your Mac. There are no accounts, cloud uploads, ads, or analytics.
- **Session Recovery Directory**: `~/Library/Application Support/MacPad` (retained across app uninstalls to protect unsaved drafts; inspect, export, or clean up archived diagnostics via *MacPad → Privacy and Recovery Data…*).
- **Preferences Domain**: `local.macpad.editor` (`UserDefaults`).

## Contributing & License

Contributions, bug reports, and optimization pull requests are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) for development workflows, localization updates, and testing guidelines.

MacPad's original source code is licensed under the [MIT License](LICENSE). Vendored Tree-sitter runtime, grammars, VS Code theme attributions, and Sparkle notices retain their upstream licenses—see [Vendor/NOTICE.md](Vendor/NOTICE.md), [Vendor/SOURCES.json](Vendor/SOURCES.json), and `MacPad/Resources/ThirdPartyNotices/`.
