# Contributing to MacPad

Thank you for your interest in contributing to **MacPad**! MacPad aims to be a fast, reliable, genuinely native macOS text, code, and large-log editor. Community contributions and optimizations are warmly welcome across areas such as:

- Text layout, viewport rendering, and multi-GiB virtual log indexing/scrolling performance
- Additional Tree-sitter language grammars and structural formatters
- Character encoding heuristics, complex Input Method Editor (IME) handling, and macOS Accessibility
- Side-by-side diff pairing, regex search ergonomics, tabular column editing, and multi-caret editing
- UI localization improvements or additional interface languages
- Bug fixes and automated regression tests

---

## 1. Prerequisites

- **macOS 13.0 or later** (Apple Silicon or Intel)
- **Xcode** or **Xcode Command Line Tools** (`xcode-select --install`)
- **Python 3** (standard library only—no third-party `pip` packages are required)

All native C dependencies (`Vendor/tree-sitter` and 15 language grammars) are vendored at pinned versions inside the repository. Building and testing require **no network access**.

## 2. Building Locally

- **Fast single-architecture development build** (recommended for day-to-day iteration):
  ```sh
  MACPAD_TARGET=$(uname -m)-apple-macosx13.0 bash scripts/build.sh
  open dist/MacPad.app
  ```
- **Universal binary build** (`arm64` + `x86_64`):
  ```sh
  bash scripts/build.sh
  ```
- **Regenerating `MacPad.xcodeproj`**:
  Whenever you add, rename, or remove `.swift` files under `MacPad/`, `MacPadTests/`, or `MacPadUITests/`, run the deterministic project generator:
  ```sh
  python3 scripts/generate-project.py
  ```

## 3. Localization Workflow

MacPad includes built-in UI string tables for **English (`en`), German (`de`), Japanese (`ja`), and Simplified Chinese (`zh-Hans`)**. All `MacPad/Resources/*.lproj/Localizable.strings` files are deterministically generated—**do not edit `.strings` files by hand**:

1. Add or update string entries in `scripts/localizations.py` and `scripts/localizations-de.json` (ensuring format specifiers such as `%@`, `%ld`, and `%llu` match in count and order across all four locales).
2. Regenerate and validate the string tables:
   ```sh
   python3 scripts/localizations.py
   python3 scripts/test-localizations.py
   ```

## 4. Running Tests Before Submitting

MacPad ships with a comprehensive native CLI smoke and regression test suite covering crash-safe WAL session journaling, atomic file saving and external-modification races, incremental Tree-sitter highlighting, side-by-side diffing and hunk merging, tabular alignment, directory search budgets, and localization validation. Every test runner uses an isolated temporary `MACPAD_TEST_ROOT` directory and never touches personal user data.

Before opening a Pull Request, run the full verification suite:

```sh
bash scripts/test-all.sh
```

If your changes touch `MappedLogFile` or `VirtualLogView` (large-file virtual log mode), also run the large-file suite:

```sh
bash scripts/test-mapped.sh
bash scripts/test-mapped.sh --ui-smoke
```

## 5. Engineering Guidelines

- **Native & Lightweight**: Keep the stack pure SwiftUI + AppKit + system frameworks. Avoid introducing WebViews, Electron components, or heavy external runtimes.
- **Zero Data Loss Invariant**: File saves, batch folder replacements, and session journal transitions must preserve atomic writes, baseline byte verification, and active IME composition (`hasMarkedText()`) guards. Never silently discard unsaved user edits.
- **Main-Thread Responsiveness**: File I/O, encoding conversion, syntax parsing, JSON validation, diff computation, and multi-file searches belong on background tasks with request-generation checks and cooperative cancellation.
- **Third-Party Attribution**: If you add or update any vendored component under `Vendor/`, retain its upstream `LICENSE` and `SOURCE.json` (including repository URL, pinned tag/commit, and archive SHA-256), then run `python3 scripts/prepare-notices.py` to refresh bundled notices.

## 6. Pull Request Checklist

1. Fork the repository and create a focused branch from `main` (e.g., `feat/toml-grammar` or `fix/ime-caret-sync`).
2. Implement your change and add or update regression coverage under `MacPadTests/` where appropriate.
3. Confirm `bash scripts/test-all.sh` exits with `0`.
4. Open a Pull Request with a clear summary of the motivation, design, and verification steps.
