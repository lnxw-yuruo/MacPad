# Changelog

All notable public changes to **MacPad** are documented in this file.

## [1.0.2] - 2026-12-31 — Open-Source Free Edition

### Changed
- **100% Free & Open Source (MIT License)**: Removed all paid gating, StoreKit 2 trial/purchase verification, and website license key activation checks. Every editing, batch replacement, file comparison, and workspace management capability is now unrestricted across all builds.
- Simplified distribution configuration (`DistributionChannel`) while retaining optional sandboxed Mac App Store (`MacPad-MAS`) build support and Sparkle signed update integration.
- Added open-source documentation (`README.md`, `README_EN.md`, `CONTRIBUTING.md`, `LICENSE`) and cleaned up localization tables across all four languages.

## [1.0.1] - 2026-12-08

### Fixed
- **Untitled Draft Numbering**: Creating new untitled tabs now reuses the lowest unoccupied `new N` number (e.g., creating `new 2` when `new 1` and `new 3` are open, and resetting to `new 1` when all untitled tabs are closed) without renaming existing open drafts.

## [1.0.0] - 2026-12-08

### Added
- **German Localization (`de`)**: Full German interface support alongside Simplified Chinese (`zh-Hans`), English (`en`), and Japanese (`ja`), with automatic locale detection for German-speaking regions and live in-app switching.
- Preserved dynamic Undo/Redo action titles across all four languages when switching interface languages at runtime.

## [0.2.1] - 2026-12-02

### Added
- **Independent Text Highlight Colors**: Separate customizable background colors (color picker, HEX input, live preview, and per-role reset) for selected text and matching occurrences.
- **Tabular Column Alignment & Column Append**: Automatic elastic TextKit tab-stop alignment when pasting spreadsheet/TSV tables (or toggled via context menu) without mutating underlying text bytes, plus *Paste as New Columns on Right* with single-step undo.
- **Live JSON Syntax Diagnostics**: Background lexer/structure validation in JSON mode with native red underline on the first error and one-click status bar navigation.
- **Compact Join**: *Edit → Line Operations → Compact Join (Remove Whitespace)* to strip all Unicode whitespace within the selection or entire document in a single undoable edit.
- **Editable Side-by-Side File Comparison**: Dedicated native diff window supporting open tabs or disk files, bounded Myers diffing with line-similarity pairing and inline grapheme highlights, direct two-pane editing synced to source tabs, 15-language syntax highlighting, structural formatting, customizable diff colors, right-side change overview bar, and per-block undoable merge.
- **Per-Region Color Themes & Workspace File Management**: Independent background customization and presets for Sidebar, Toolbar/Tabs/Status Bar, and Editor; folder tree context actions (New File, New Folder, Rename, Move to Trash) with automatic open-tab path remapping.

### Fixed
- Eliminated race conditions between background external-change checks and atomic file saves.
- Prevented duplicate main windows from detaching the active AppKit editor view.
- Added 2-second cancellable execution budgets for user regular expressions and request-generation cancellation across find, count, and directory replacement pipelines.

## [0.2.0] - 2026-11-17

### Added
- **Folder Workspace Sidebar**: Lazy-loading native `NSOutlineView` directory tree with session-persisted root and expanded folder states.
- **Native Tree-sitter Syntax Highlighting**: Statically linked Tree-sitter v0.25.6 C runtime and 15 vendored language grammars with VS Code Dark+ / Light+ inspired color roles and viewport-cached incremental rendering.

## [0.1.0] - 2026-11-16

### Added
- Initial native macOS SwiftUI + AppKit editor supporting `arm64` and `x86_64` (macOS 13.0+).
- Multi-tab scratchpad workflow with checksummed WAL `SessionJournal`, dual snapshots, and crash-safe recovery.
- Read-only virtual log viewer for files over `8 MiB` using APFS copy-on-write snapshots, bounded `mmap` windows, background line indexing, and streaming KMP exact search/count (verified on 1 GiB and 2 GiB logs).
- Rectangular column selection (`Option`-drag), multi-caret editing (`Command–Option`-click), sequential numbering, line operations, encoding detection/conversion, and floating find/replace panel.
