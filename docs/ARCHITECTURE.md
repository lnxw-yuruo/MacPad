# MacPad Architecture

MacPad is a native macOS 13.0+ text, code, and large-log editor built with SwiftUI, AppKit, system frameworks, and a statically linked Tree-sitter C syntax runtime.

## 1. Core Editor (`AppState`, `EditorDocument`, `EditorSurface`)

- **`AppState`** coordinates document lifecycle, file panels, atomic saves, search/replace pipelines, workspace tree state, and tab ordering.
- **`EditorDocument`** owns in-memory text, disk baseline bytes, character encoding, line-ending style, BOM flag, syntax language, caret/selection ranges, and scroll offsets.
- **`EditorSurface`** lazily provisions an isolated AppKit editing stack (`EditorTextView`, `NSTextStorage`, `UndoManager`, `EditorScrollView`, and `LineNumberRuler`) per regular tab and reuses the instance across tab switches.
- **`EditorTextView`** integrates native text input, rectangular column selection (`Option`-drag), multi-caret editing (`Command–Option`-click), clipboard handling, and trackpad pinch zoom. Batch edits pass through `shouldChangeText` / `didChangeText` so every mutation participates cleanly in native undo/redo.

## 2. Incremental Syntax Highlighting & Text Highlight Palettes

- **`SyntaxHighlightEngine`** maintains a serial background parser and incremental Tree-sitter syntax tree per surface (capped at `2 MiB` of UTF-8 source per regular editor so larger buffers remain responsive in plain-text mode). Query captures map to unified semantic roles and paint only the visible viewport via `NSLayoutManager` temporary foreground attributes after verifying exact UTF-8 byte revisions and deferring during active IME marked-text composition.
- **`SelectionHighlightEngine`** paints exact occurrences of the current selection across the visible viewport using independent temporary background attributes.
- **`TextHighlightTheme`** (persisted under `textHighlightTheme` in `EditorSettings`) stores independent optional normalized HEX overrides for selected-text background (`selectionHex`) and matching-occurrence background (`matchingHex`), preserving legible foreground contrast and surviving global light/dark appearance switches.
- **Color Panel Isolation**: Both regular and comparison `NSTextView` instances set `usesFontPanel = false` so active `NSColorWell` pickers never feed text foreground attributes back into region background settings.

## 3. Tabular Column Alignment & Right-Column Append

- **`TabularText`** is a bounded Foundation model that splits records across `CR` / `LF` / `CRLF` and fields across `Tab` without mutating underlying bytes or padding spaces. Right-column append pairs clipboard rows from the start of the contiguous block (or explicit multi-line selection), pads short rows with tabs, rejects malformed quoted cells containing embedded tabs/newlines, and applies through a single undoable `EditorSurface.replace`.
- **`TabularLayout`** measures column widths off the main thread using a detached `NSFont` snapshot and installs shared `NSTextTab` stops on paragraph styles without modifying `NSTextStorage` characters or dirtying the document. Disabling tabular alignment restores the user's previous word-wrap mode.

## 4. Live JSON Syntax Diagnostics & Compact Join

- **`JSONSyntaxValidator`** is an iterative, non-recursive Foundation lexer and container state machine (bounded to `8 MiB`, `512` nesting levels, and a `2 s` cancellable budget). It reports the exact UTF-16 range, 1-based line/column, and reason for the first syntax error.
- **`JSONDiagnosticEngine`** runs per `EditorSurface` with a `250 ms` debounce, a single active worker, and latest-only queuing. Errors render via native `NSLayoutManager` temporary spelling-underline attributes without altering text storage or undo history, paired with a clickable status-bar indicator.
- **`TextTools.compactJoinEdit`** performs a single pass over Unicode scalars to strip all `White_Space` scalars plus `U+200B` and `U+FEFF` across either the active selection or full document in one undoable edit.

## 5. Crash-Safe Session Journaling & File Access

- **`SessionJournal`** uses a single-writer file lock, monotonic sequence numbers, and CRC-verified records. Edits append UTF-16-safe deltas while metadata events record cursor/scroll updates and tab membership changes. Periodic compaction writes dual rotating snapshots (`session-v2.json` and backup) and truncates committed WAL entries after `fsync` barriers.
- **`SessionEmergencyStore`** provides per-instance lock-isolated emergency recovery files when normal session storage encounters I/O errors or termination fallback, merging divergent drafts without overwriting live buffers on next startup.
- **`FileAccessService`** persists security-scoped bookmarks and manages reference-counted `FileAccessLease` scopes across background folder enumeration, large-file opening, and atomic saves, automatically remapping descendants when a workspace root moves or is renamed.

## 6. Multi-GiB Virtual Log Viewer (`MappedLogFile` & `VirtualLogView`)

Files over `8 MiB` open as read-only virtual log tabs:

- On APFS volumes, **`MappedLogFile`** creates a copy-on-write snapshot via `clonefile` (immediately unlinked while holding the open descriptor so the kernel reclaims storage even after `SIGKILL`) and maps bounded `8 MiB` `MAP_PRIVATE` windows on demand—eliminating `SIGBUS` crashes if an external process truncates the live log file. Non-APFS volumes automatically fall back to bounded `pread` buffers with size/mtime change detection.
- **`VirtualLogDocumentView`** renders only visible rows inside a native `NSScrollView`, displaying the first screen after scanning at most `256 KiB` while background indexing records byte-offset checkpoints every `1 MiB` and runs cancellable streaming KMP search and non-overlapping match counts.

## 7. Side-by-Side Editable File Comparison

- **`FileComparisonService`** computes exact UTF-8 line diffs using bounded Myers (`250,000` trace cells, falling back to unique/low-frequency LCS anchors within an `8,000,000`-step budget up to `8 MiB` / `200,000` lines per side), followed by similarity-based modified-line pairing and grapheme-level inline diff spans.
- **`FileComparisonModel`** & **`FileComparisonScrollView`** host two native `NSTextView` panes using paragraph spacing for alignment gaps—so copying, editing, and saving never include synthetic placeholder lines. Edits in either pane validate source byte revisions and route directly through the underlying `EditorSurface` undo stack. **`ComparisonOverviewNSView`** renders a 45 pt proportional minimap bar along the right edge for instant hunk and line navigation.

## 8. Search Pipeline, Folder Workspace & Distribution Channels

- **Unified Search Pipeline**: `AppState` serializes current-document, open-tab, and folder searches/replacements under generation tokens, awaiting cancelled predecessors and enforcing a `2 s` ICU regex progress timeout. Directory replacement previews matches first, skips open tabs, revalidates disk bytes per file, and writes atomically while preserving encoding and BOM.
- **Workspace Sidebar**: `WorkspaceService` and `NSOutlineView` lazily load directory trees off the main thread, persist expanded paths in session snapshots, and remap open tab URLs across file/folder rename and Trash operations.
- **Distribution Channels & Updates**: `DistributionChannel` isolates `development`, `direct` (`MACPAD_DIRECT`, enabling optional Sparkle 2 signed appcast updates gated by `UpdateConfiguration` and session-safe `UpdateInstallPreparation`), and `app-store` (`MACPAD_APP_STORE`, App Sandbox) at compile time. All channels provide full, unrestricted editing functionality.
- **Vendored Native Build**: `Vendor/` pins Tree-sitter v0.25.6 and 15 grammars with archive SHA-256 manifests (`Vendor/SOURCES.json`). Build scripts embed highlight queries into C, serialize per-architecture builds with kernel file locks, link `libMacPadSyntax.a` statically, and bundle upstream licenses into `MacPad/Resources/ThirdPartyNotices/`.
