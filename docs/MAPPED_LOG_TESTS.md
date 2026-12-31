# Windowed `mmap` & Virtual Log Viewer Benchmarks

## Design & Supported Scope

For files larger than `8 MiB`, `MappedLogFile` creates a read-only copy-on-write snapshot on APFS via `clonefile` and maps bounded `8 MiB` windows on demand using `MAP_PRIVATE`, unmapping immediately after each access. Because the snapshot inode is isolated from subsequent writes, deletions, or truncations on the original log file, external log rotation cannot trigger `SIGBUS` faults. Immediately after validating the snapshot descriptor, MacPad unlinks the temporary path so the kernel automatically releases the CoW inode even if the process terminates abnormally (`SIGKILL`).

On volumes that do not support `clonefile`, `MappedLogFile` automatically falls back to bounded `pread` windows paired with file-size and modification-time checks before and after each read, prompting for reopen if the underlying file mutates. The active backend is shown in the viewer header.

- **Encodings & Line Endings**: Supports valid UTF-8 and UTF-8 with BOM across `LF`, `CRLF`, and `CR`. UTF-16, embedded `NUL` bytes, and invalid UTF-8 sequences report explicit errors.
- **Instant First Paint**: Opening scans at most `256 KiB` to decode visible row prefixes before background indexing begins. Full UTF-8 validation completes during background indexing.
- **Checkpointed Background Indexing**: The background indexer scans window-by-window with cooperative cancellation, recording byte-offset and line-number checkpoints at every line start separated by at least `1 MiB` (~1,024 checkpoints for 1 GiB, ~2,048 for 2 GiB). Until indexing finishes, total line counts are marked as estimates; once complete, `Go to Line` navigates directly via checkpoint seeks.
- **Virtualized Rendering (`VirtualLogDocumentView`)**: Custom `NSScrollView` document view that decodes and draws only visible lines plus a small prefetch margin. Long lines display their first `4,096` UTF-8 bytes truncated cleanly on a Unicode scalar boundary. Supports inertial scrolling, horizontal scrolling, pinch-to-zoom font sizing, keyboard navigation, and `Cmd+C` row copying.
- **Streaming KMP Search & Count**: Exact case-sensitive UTF-8 search (`1` to `65,536` bytes) streams across `mmap` window boundaries using Knuth–Morris–Pratt state without loading the file into heap memory. Match counting uses non-overlapping semantics in a single pass.

## Reproducing the Suite

Run from the repository root:

```sh
bash scripts/test-mapped.sh
bash scripts/test-mapped.sh --ui-smoke
bash scripts/test-mapped.sh --gib=1
bash scripts/test-mapped.sh --gib=2
```

The test harness compiles with `-O` targeting macOS 13.0 using only system Swift, Foundation, and AppKit. Synthetic 1 GiB and 2 GiB fixtures are generated inside isolated temporary UUID directories with a unique search token placed at the end of the file and automatically cleaned up on exit. Performance assertions enforce cumulative peak RSS below `120 MiB`.

Functional assertions cover UTF-8/BOM, `CR`/`LF`/`CRLF`, cross-window long-line matches, non-overlapping counts, invalid/truncated UTF-8 rejection, index/search cancellation, `4,096`-byte scalar-safe line truncation, line jumping, snapshot stability after truncating the source file to zero bytes (`st_nlink == 0`), and `pread` fallback mutation detection. The `--ui-smoke` mode renders a 100,000-line virtual document offscreen, scrolls to line 50,000, and verifies bounded accessibility text and bitmap output.

## Reference Measurements

Measured on Apple M4 (`Mac16,10`, 10-core, 16 GiB RAM, macOS, Apple Swift 6.1.2, APFS `clonefile` snapshot + windowed `mmap`):

| Fixture Size | Snapshot Open & First-Screen Decode | Full Line Index | End-of-File Search | Full Non-Overlapping Count |
|---|---|---|---|---|
| **1 GiB** | `0.0029 s` (2.9 ms) | `3.524 s` | `1.740 s` | `1.725 s` |
| **2 GiB** | `0.0029 s` (2.9 ms) | `7.772 s` | `5.147 s` | `5.350 s` |

| Fixture Size | Peak RSS (First Screen) | Peak RSS (Post-Index) | Peak RSS (Post-Search & Count) | Exact Line Count |
|---|---|---|---|---|
| **1 GiB** | `33.3 MiB` (`33,292,288 B`) | `37.0 MiB` (`36,995,072 B`) | `37.0 MiB` (`36,995,072 B`) | `13,591,553` |
| **2 GiB** | `33.3 MiB` (`33,325,056 B`) | `37.0 MiB` (`37,027,840 B`) | `37.0 MiB` (`37,027,840 B`) | `27,183,105` |

> Note: RSS figures come from `getrusage` across the entire CLI test process (including fixture generation buffers and runtime overhead). First-screen latency measures snapshot creation, descriptor validation, and decoding the initial 60 rows. Warm filesystem cache effects apply because fixtures are freshly written prior to measurement.
