import Foundation
import Darwin
import AppKit

@main struct MappedLogSmoke {
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacPad-mapped-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("unicode.log")
        let text = "\u{feff}first\r\n中文😀\rthird\nlast"
        try Data(text.utf8).write(to: url)
        let file = try MappedLogFile(url: url)
        if file.hasStableSnapshot { precondition(file.hasUnlinkedSnapshot, "Snapshot inode must have no directory entry") }
        let first = try file.viewport(firstLine: 1, count: 40, index: nil)
        precondition(first.rows.map(\.text) == ["first", "中文😀", "third", "last"])
        let index = try file.buildIndex()
        precondition(index.isComplete && index.lineCount == 4)
        let second = try file.viewport(firstLine: 2, count: 1, index: index)
        precondition(second.rows.first?.text == "中文😀")
        let match = try file.find(literal: "中文😀\rthird", fromByteOffset: 0)
        precondition(match?.lowerBound == UInt64(Data("\u{feff}first\r\n".utf8).count))
        let matchLine = try file.lineNumber(atByteOffset: match!.lowerBound, index: index)
        precondition(matchLine == 2)
        let occurrences = try file.count(literal: "i")
        precondition(occurrences == 2)
        let fallback = try MappedLogFile(url: url, preferSnapshot: false)
        let fallbackRows = try fallback.viewport(firstLine: 1, count: 40, index: nil)
        precondition(!fallback.hasStableSnapshot && fallbackRows.rows.map(\.text) == first.rows.map(\.text))
        // The reader's snapshot remains stable when the source is truncated in place.
        let writer = try FileHandle(forWritingTo: url)
        try writer.truncate(atOffset: 0)
        try writer.close()
        do { _ = try fallback.buildIndex(); preconditionFailure("Fallback must reject a changed file") }
        catch MappedLogError.changed { }
        if file.hasStableSnapshot {
            let stable = try file.viewport(firstLine: 1, count: 40, index: index)
            precondition(stable.rows.first?.text == "first")
            let stableIndex = try file.buildIndex()
            let stableMatch = try file.find(literal: "中文😀", fromByteOffset: 0)
            let stableCount = try file.count(literal: "i")
            precondition(stableIndex.lineCount == 4 && stableMatch != nil && stableCount == 2)
        } else {
            do { _ = try file.viewport(firstLine: 1, count: 40, index: index); preconditionFailure("Change detection required") }
            catch MappedLogError.changed { }
        }
        let long = String(repeating: "x", count: MappedLogFile.windowSize + 2) + "\r\nend"
        try Data(long.utf8).write(to: url)
        let longFile = try MappedLogFile(url: url)
        let longFirst = try longFile.viewport(firstLine: 1, count: 20, index: nil)
        precondition(longFirst.rows.count == 1 && longFirst.rows[0].isTruncated)
        precondition(longFirst.rows[0].text.utf8.count <= MappedLogFile.renderedLineByteLimit)
        let longIndex = try longFile.buildIndex()
        precondition(longIndex.lineCount == 2)
        let last = try longFile.viewport(firstLine: 2, count: 20, index: longIndex)
        precondition(last.rows.first?.text == "end")
        let combined = try longFile.viewport(firstLine: 1, count: 20, index: longIndex)
        precondition(combined.rows.map(\.text).last == "end", "Indexed long row must not starve subsequent visible rows")
        let crossing = try longFile.find(literal: "xxx\r\nend", fromByteOffset: 0)
        precondition(crossing?.upperBound == longFile.byteCount)
        let consecutiveText = String(repeating: String(repeating: "y", count: 100_000) + "\r\n", count: 5) + "tail"
        try Data(consecutiveText.utf8).write(to: url)
        let consecutiveFile = try MappedLogFile(url: url)
        let consecutiveIndex = try consecutiveFile.buildIndex()
        let partialIndex = MappedLogIndex(checkpoints: consecutiveIndex.checkpoints, lineCount: consecutiveIndex.lineCount,
                                         scannedBytes: consecutiveIndex.scannedBytes, isComplete: false)
        let partialRows = try consecutiveFile.viewport(firstLine: 2, count: 5, index: partialIndex)
        precondition(partialRows.rows.last?.text == "tail", "Published partial checkpoints also support row-tail skips")
        let consecutiveRows = try consecutiveFile.viewport(firstLine: 1, count: 6, index: consecutiveIndex)
        precondition(consecutiveRows.rows.count == 6 && consecutiveRows.rows.last?.text == "tail", "Consecutive oversized lines must retain following rows within scan budget")
        try Data((String(repeating: "z", count: 300_000) + "\r").utf8).write(to: url)
        let finalCRFile = try MappedLogFile(url: url)
        let finalCRIndex = try finalCRFile.buildIndex()
        let finalCRRows = try finalCRFile.viewport(firstLine: 1, count: 2, index: finalCRIndex)
        precondition(finalCRRows.rows.count == 2 && finalCRRows.rows.last?.text == "", "Long final CR preserves terminating empty row")
        try Data(String(repeating: String(repeating: "q", count: 5000) + "\n", count: 100).utf8).write(to: url)
        let budgetFile = try MappedLogFile(url: url)
        let budgetIndex = try budgetFile.buildIndex()
        let budgetRows = try budgetFile.viewport(firstLine: 1, count: 100, index: budgetIndex)
        precondition(budgetRows.rows.count <= 64, "Row-tail skips retain the 256 KiB per-pass budget")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try longFile.buildIndex()
        }
        do { _ = try await cancelled.value; preconditionFailure("Index cancellation required") }
        catch is CancellationError { }
        for bytes in [[UInt8](arrayLiteral: 0xff, 0xfe, 0, 0), [0xed, 0xa0, 0x80], [0xf0, 0x80, 0x80, 0x80], [0xe4, 0xb8]] {
            try Data(bytes).write(to: url)
            do {
                let invalid = try MappedLogFile(url: url)
                _ = try invalid.buildIndex()
                preconditionFailure("Invalid UTF8 accepted")
            } catch MappedLogError.invalidUTF8 { }
        }
        try Data("aaaaa".utf8).write(to: url)
        let repeated = try MappedLogFile(url: url)
        let nonoverlapping = try repeated.count(literal: "aa")
        precondition(nonoverlapping == 2)
        let cancelledCount = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try repeated.count(literal: "a")
        }
        do { _ = try await cancelledCount.value; preconditionFailure("Count cancellation required") }
        catch is CancellationError { }
        print("PASS mmap UTF8/BOM/CRLF, line navigation, long lines, cross-window search, stable snapshot, cancellation")
        if CommandLine.arguments.contains("--ui-smoke") {
            let uiURL = directory.appendingPathComponent("view.log")
            try Data(String(repeating: "virtual line 中文\n", count: 100_000).utf8).write(to: uiURL)
            let uiFile = try MappedLogFile(url: uiURL)
            let uiIndex = try uiFile.buildIndex()
            try await checkView(file: uiFile, index: uiIndex)
            let overscanText = String(repeating: "x", count: 9 * 1_048_576) + "\n" + (2...200).map { "visible-row-\($0)" }.joined(separator: "\n")
            try Data(overscanText.utf8).write(to: uiURL)
            let overscanFile = try MappedLogFile(url: uiURL)
            try await checkLongLineView(file: overscanFile, index: overscanFile.buildIndex())
            let tallText = (1...150).map { "tall-row-\($0) " + String(repeating: "x", count: 5000) }.joined(separator: "\n")
            try Data(tallText.utf8).write(to: uiURL)
            let tallFile = try MappedLogFile(url: uiURL)
            try await checkTallView(file: tallFile, index: tallFile.buildIndex())
        }
        if let value = CommandLine.arguments.first(where: { $0.hasPrefix("--gib=") }), let gib = Int(value.dropFirst(6)) {
            try measure(gib: gib, url: directory.appendingPathComponent("large.log"))
        }
    }

    @MainActor static func checkView(file: MappedLogFile, index: MappedLogIndex) async throws {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        let view = VirtualLogDocumentView(file: file)
        scroll.documentView = view
        view.connect(to: scroll)
        view.update(index: index)
        let count = try file.count(literal: "virtual line 中文")
        precondition(count == 100_000)
        var reported: UInt64 = 0
        view.onLineChanged = { reported = $0 }
        view.go(to: 50_000)
        for _ in 0..<100 {
            if let value = view.accessibilityValue() as? String, value.contains("virtual line 中文") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(view.frame.height > 1_000_000)
        precondition(reported == 50_000)
        let visible = view.accessibilityValue() as? String ?? ""
        precondition(visible.contains("virtual line 中文"))
        precondition(visible.utf8.count < 100_000)
        let originalOffset = scroll.contentView.bounds.origin
        let palette = RegionPalette(theme: RegionTheme(backgroundHex: "#DDF4EE"), region: .editor, fallback: NSAppearance(named: .aqua)!)
        view.applyTheme(palette)
        precondition(scroll.backgroundColor == palette.background)
        precondition(scroll.contentView.bounds.origin == originalOffset, "log theme preserves the viewport")
        precondition(view.accessibilityValue() as? String == visible, "log theme preserves cached rows")
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.visibleRect) else {
            preconditionFailure("Viewport bitmap required")
        }
        precondition(bitmap.pixelsHigh < 1000)
        view.cacheDisplay(in: view.visibleRect, to: bitmap)
        let background = bitmap.colorAt(x: bitmap.pixelsWide - 2, y: bitmap.pixelsHigh - 2)!
        precondition(RegionPalette.hex(background) == "#DDF4EE", "virtual log paints the custom background")
        view.stop()
        print("PASS native virtual NSScrollView, 100000-line document, line50000 scroll, bounded accessibility viewport")
    }

    @MainActor static func checkLongLineView(file: MappedLogFile, index: MappedLogIndex) async throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let view = VirtualLogDocumentView(file: file)
        scroll.documentView = view
        view.connect(to: scroll)
        view.update(index: index)
        for line: UInt64 in [2, 5, 13, 14, 2, 13] {
            if line == 14 {
                scroll.setFrameSize(NSSize(width: 700, height: 850))
                view.update(index: index)
            }
            // Coalesce several navigation requests to exercise cancellation of obsolete loads.
            view.go(to: 190)
            view.go(to: 1)
            view.go(to: line)
            let marker = "visible-row-\(line)\n"
            for _ in 0..<200 {
                if (view.accessibilityValue() as? String ?? "").contains(marker) { break }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            if !(view.accessibilityValue() as? String ?? "").contains(marker) { fputs("FAIL true viewport missing row \(line) after oversized preceding line\n", stderr) }
            precondition((view.accessibilityValue() as? String ?? "").contains(marker), "True viewport must load after 9 MiB overscan line")
        }
        view.stop()
        print("PASS true visible rows after oversized preceding line and rapid reverse navigation")
    }

    @MainActor static func checkTallView(file: MappedLogFile, index: MappedLogIndex) async throws {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 900, height: 2200))
        let view = VirtualLogDocumentView(file: file)
        scroll.documentView = view
        view.connect(to: scroll)
        view.update(index: index)
        for _ in 0..<200 {
            if (view.accessibilityValue() as? String ?? "").contains("tall-row-95 ") { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let visible = view.accessibilityValue() as? String ?? ""
        if !visible.contains("tall-row-95 ") { fputs("FAIL tall viewport continuation missing visible row95\n", stderr) }
        precondition(visible.contains("tall-row-95 "), "Tall view continues bounded passes to fill real visible rows")
        view.stop()
        print("PASS tall viewport continues bounded oversized-row batches")
    }

    static func measure(gib: Int, url: URL) throws {
        precondition(FileManager.default.createFile(atPath: url.path, contents: nil))
        let writer = try FileHandle(forWritingTo: url)
        let row = Data("2026-11-16 INFO 中文 mapped log entry 0123456789 abcdefghijklmnopqrstuvwxyz\r\n".utf8)
        var block = Data()
        while block.count + row.count <= 1_048_576 { block.append(row) }
        let size = gib * 1_073_741_824
        let marker = Data("UNIQUE-MAPPED-END".utf8)
        var remaining = size - marker.count
        while remaining > 0 {
            let count = min(remaining, block.count)
            try autoreleasepool { try writer.write(contentsOf: count == block.count ? block : Data(repeating: 97, count: count)) }
            remaining -= count
        }
        try writer.write(contentsOf: marker)
        try writer.close()
        let start = Date()
        let file = try MappedLogFile(url: url)
        let first = try file.viewport(firstLine: 1, count: 60, index: nil)
        precondition(first.rows.count == 60 && file.byteCount == UInt64(size))
        let viewed = Date()
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "%d GiB %@ first viewport %.4fs RSS %lld", gib, file.backendDescription, viewed.timeIntervalSince(start), usage.ru_maxrss))
        let index = try file.buildIndex()
        let indexed = Date()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "%d GiB index %.3fs lines %llu checkpoints %d RSS %lld", gib, indexed.timeIntervalSince(viewed), index.lineCount, index.checkpoints.count, usage.ru_maxrss))
        let found = try file.find(literal: "UNIQUE-MAPPED-END", fromByteOffset: 0)
        precondition(found?.upperBound == file.byteCount)
        let searched = Date()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "%d GiB search %.3fs RSS %lld", gib, searched.timeIntervalSince(indexed), usage.ru_maxrss))
        let occurrences = try file.count(literal: "UNIQUE-MAPPED-END")
        precondition(occurrences == 1)
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "%d GiB count %.3fs RSS %lld", gib, Date().timeIntervalSince(searched), usage.ru_maxrss))
        precondition(usage.ru_maxrss < 120 * 1_048_576, "Windowed mapping RSS regression")
    }
}
