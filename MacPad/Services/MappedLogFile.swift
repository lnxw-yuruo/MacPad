import Foundation
import Darwin

struct MappedLogIndex: Sendable {
    struct Checkpoint: Sendable {
        let byteOffset: UInt64
        let line: UInt64
    }
    let checkpoints: [Checkpoint]
    let lineCount: UInt64
    let scannedBytes: UInt64
    let isComplete: Bool
}

struct MappedLogRow: Sendable {
    let byteOffset: UInt64
    let line: UInt64
    let text: String
    let isTruncated: Bool
}

struct MappedLogViewport: Sendable {
    let rows: [MappedLogRow]
    let isEstimated: Bool
}

enum MappedLogError: LocalizedError {
    case invalidUTF8, changed, invalidQuery, invalidLine
    var errorDescription: String? {
        switch self {
        case .invalidUTF8: return "日志查看器仅支持有效 UTF-8 / UTF-8 BOM 文本。"
        case .changed: return "源文件发生变化，请重新打开。"
        case .invalidQuery: return "请输入 1 至 65536 UTF-8 字节的精确搜索文本。"
        case .invalidLine: return "行号超出日志范围。"
        }
    }
}

/// Immutable descriptor and independent short-lived mappings allow concurrent viewport/index/search.
/// APFS clone snapshots isolate mappings from external truncation. Other volumes use checked pread.
final class MappedLogFile: @unchecked Sendable {
    static let windowSize = 8 * 1_048_576
    static let renderedLineByteLimit = 4096
    static let viewportScanLimit = 262_144
    let byteCount: UInt64
    let contentStart: UInt64
    let hasStableSnapshot: Bool
    let backendDescription: String
    private let descriptor: Int32
    private let snapshotDirectory: URL?
    private let initialStat: stat
    private let allocationPageSize = Int(getpagesize())

    var hasUnlinkedSnapshot: Bool {
        guard hasStableSnapshot else { return false }
        var info = stat()
        return fstat(descriptor, &info) == 0 && info.st_nlink == 0
    }

    init(url: URL, preferSnapshot: Bool = true) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("MacPad-log-snapshot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
        let snapshot = directory.appendingPathComponent("snapshot")
        let cloned = preferSnapshot && url.withUnsafeFileSystemRepresentation { source in
            snapshot.withUnsafeFileSystemRepresentation { destination in clonefile(source!, destination!, 0) == 0 }
        }
        if !cloned { try? FileManager.default.removeItem(at: directory) }
        let path = cloned ? snapshot : url
        let fd = path.withUnsafeFileSystemRepresentation { Darwin.open($0!, O_RDONLY | O_CLOEXEC | O_NONBLOCK) }
        guard fd >= 0 else {
            if cloned { try? FileManager.default.removeItem(at: directory) }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else {
            Darwin.close(fd)
            if cloned { try? FileManager.default.removeItem(at: directory) }
            throw POSIXError(.EINVAL)
        }
        var prefix = [UInt8](repeating: 0, count: 4)
        let count = pread(fd, &prefix, 4, 0)
        let bom: UInt64 = count >= 3 && prefix.prefix(3).elementsEqual([0xef, 0xbb, 0xbf]) ? 3 : 0
        if count > 0 && (prefix[0] == 0xff || prefix[0] == 0xfe || prefix.prefix(count).contains(0)) {
            Darwin.close(fd)
            if cloned { try? FileManager.default.removeItem(at: directory) }
            throw MappedLogError.invalidUTF8
        }
        descriptor = fd
        initialStat = info
        byteCount = UInt64(info.st_size)
        contentStart = bom
        hasStableSnapshot = cloned
        var retainedDirectory: URL? = cloned ? directory : nil
        if cloned {
            // An open descriptor retains the CoW inode after unlink, including across mappings.
            // No pathname remains to orphan if the process is killed before deinit executes.
            let unlinked = snapshot.withUnsafeFileSystemRepresentation { Darwin.unlink($0!) == 0 }
            if unlinked && directory.withUnsafeFileSystemRepresentation({ Darwin.rmdir($0!) == 0 }) {
                retainedDirectory = nil
            }
        }
        snapshotDirectory = retainedDirectory
        backendDescription = cloned ? "APFS 快照 · 窗口 mmap" : "pread 安全回退 · 源文件变更检测"
    }

    deinit {
        Darwin.close(descriptor)
        if let snapshotDirectory { try? FileManager.default.removeItem(at: snapshotDirectory) }
    }

    func buildIndex(progress: @Sendable (MappedLogIndex) -> Void = { _ in }) throws -> MappedLogIndex {
        try Task.checkCancellation()
        var checkpoints = [MappedLogIndex.Checkpoint(byteOffset: contentStart, line: 1)]
        var position = contentStart
        var line: UInt64 = 1
        var pendingCR = false
        // Record boundaries after display-truncated rows as well as coarse checkpoints,
        // allowing viewport loads to skip their tails without scanning those bytes again.
        var rowStart = contentStart
        var validator = Validator()
        progress(.init(checkpoints: checkpoints, lineCount: line, scannedBytes: position, isComplete: false))
        while position < byteCount {
            try Task.checkCancellation()
            try withWindow(at: position) { buffer in
                for byte in buffer {
                    try validator.consume(byte)
                    if pendingCR {
                        line += 1
                        let next = byte == 10 ? position + 1 : position
                        if next - checkpoints.last!.byteOffset >= 1_048_576 || next - rowStart > Self.renderedLineByteLimit {
                            checkpoints.append(.init(byteOffset: next, line: line))
                        }
                        rowStart = next
                    }
                    if byte == 10 && !pendingCR {
                        line += 1
                        if position + 1 - checkpoints.last!.byteOffset >= 1_048_576 || position + 1 - rowStart > Self.renderedLineByteLimit {
                            checkpoints.append(.init(byteOffset: position + 1, line: line))
                        }
                        rowStart = position + 1
                    }
                    pendingCR = byte == 13
                    position += 1
                }
            }
            progress(.init(checkpoints: checkpoints, lineCount: line, scannedBytes: position, isComplete: false))
        }
        guard validator.remaining == 0 else { throw MappedLogError.invalidUTF8 }
        if pendingCR {
            line += 1
            if byteCount - checkpoints.last!.byteOffset >= 1_048_576 || byteCount - rowStart > Self.renderedLineByteLimit {
                checkpoints.append(.init(byteOffset: byteCount, line: line))
            }
        }
        try Task.checkCancellation()
        return .init(checkpoints: checkpoints, lineCount: line, scannedBytes: byteCount, isComplete: true)
    }

    func estimatedLineCount(index: MappedLogIndex?) -> UInt64 {
        guard let index, index.scannedBytes > contentStart else { return max(1, byteCount / 80) }
        if index.isComplete { return index.lineCount }
        let density = Double(max(index.lineCount - 1, 1)) / Double(index.scannedBytes - contentStart)
        return max(index.lineCount, UInt64(min(Double(UInt64.max / 2), Double(byteCount) * density)))
    }

    func viewport(firstLine requested: UInt64, count: Int, index: MappedLogIndex?) throws -> MappedLogViewport {
        try Task.checkCancellation()
        guard requested > 0, count > 0 else { throw MappedLogError.invalidLine }
        if let index, index.isComplete, requested > index.lineCount { throw MappedLogError.invalidLine }
        let known = requested == 1 || index.map { requested <= $0.lineCount } == true
        let checkpoint = index?.checkpoints.last(where: { $0.line <= requested })
            ?? .init(byteOffset: contentStart, line: 1)
        var position = checkpoint.byteOffset
        var line = checkpoint.line
        var skipLeading = false
        if !known {
            position = min(byteCount, UInt64(Double(byteCount) * Double(requested - 1) / Double(estimatedLineCount(index: index))))
            line = requested
            skipLeading = position > contentStart
        }
        var rowStart = position
        var rowBytes = [UInt8]()
        rowBytes.reserveCapacity(Self.renderedLineByteLimit)
        var rowLength = 0
        var pendingCR = false
        var rows = [MappedLogRow]()
        // Indexed boundaries let us skip oversized row tails without spending
        // the viewport budget on bytes that will never be drawn.
        var nextBoundaryIndex = index?.checkpoints.firstIndex(where: { $0.line > line }) ?? 0
        var scannedVisible = 0
        var finished = false
        func appendRow() throws {
            if line >= requested && !skipLeading {
                let text = try Self.decodePrefix(rowBytes, truncated: rowLength > rowBytes.count)
                rows.append(.init(byteOffset: rowStart, line: line, text: text,
                                  isTruncated: rowLength > rowBytes.count))
            }
            rowBytes.removeAll(keepingCapacity: true)
            rowLength = 0
        }
        while position < byteCount && !finished {
            try Task.checkCancellation()
            try withWindow(at: position, limit: Self.viewportScanLimit) { buffer in
                for byte in buffer {
                    if pendingCR {
                        pendingCR = false
                        if byte == 10 {
                            position += 1
                            rowStart = position
                            continue
                        }
                    }
                    if byte == 10 || byte == 13 {
                        if skipLeading { skipLeading = false }
                        else { try appendRow(); line += 1 }
                        pendingCR = byte == 13
                        rowStart = position + 1
                        if rows.count >= count { finished = true; break }
                    } else if line >= requested && !skipLeading {
                        rowLength += 1
                        if rowBytes.count < Self.renderedLineByteLimit { rowBytes.append(byte) }
                    }
                    position += 1
                    if line >= requested { scannedVisible += 1 }
                    if rowLength > Self.renderedLineByteLimit, let checkpoints = index?.checkpoints {
                        while nextBoundaryIndex < checkpoints.count && checkpoints[nextBoundaryIndex].line <= line {
                            nextBoundaryIndex += 1
                        }
                        if nextBoundaryIndex < checkpoints.count, checkpoints[nextBoundaryIndex].line == line + 1 {
                            try appendRow()
                            let next = checkpoints[nextBoundaryIndex]
                            position = next.byteOffset
                            rowStart = position
                            line = next.line
                            pendingCR = false
                            if rows.count >= count { finished = true }
                            break
                        }
                    }
                    if scannedVisible >= Self.viewportScanLimit {
                        if rowLength > 0 {
                            rowLength = max(rowLength, rowBytes.count + 1)
                            try appendRow()
                        }
                        finished = true
                        break
                    }
                }
            }
        }
        if !finished && !skipLeading && line >= requested { try appendRow() }
        return .init(rows: rows, isEstimated: !known)
    }

    func lineNumber(atByteOffset offset: UInt64, index: MappedLogIndex) throws -> UInt64 {
        let offset = min(max(offset, contentStart), byteCount)
        let checkpoint = index.checkpoints.last(where: { $0.byteOffset <= offset })!
        var position = checkpoint.byteOffset
        var line = checkpoint.line
        var previousCR = false
        while position < offset {
            try Task.checkCancellation()
            try withWindow(at: position, limit: Int(min(UInt64(Self.windowSize), offset - position))) { buffer in
                for byte in buffer {
                    if byte == 13 || (byte == 10 && !previousCR) { line += 1 }
                    previousCR = byte == 13
                }
                position += UInt64(buffer.count)
            }
        }
        return line
    }

    func find(literal: String, fromByteOffset offset: UInt64,
              progress: @Sendable (Double) -> Void = { _ in }) throws -> Range<UInt64>? {
        try scanMatches(literal: literal, fromByteOffset: offset, stopAfterFirst: true, progress: progress).first
    }

    /// Counts non-overlapping exact literal matches in one bounded-memory pass.
    func count(literal: String, progress: @Sendable (Double) -> Void = { _ in }) throws -> UInt64 {
        try scanMatches(literal: literal, fromByteOffset: contentStart, stopAfterFirst: false, progress: progress).count
    }

    private func scanMatches(literal: String, fromByteOffset offset: UInt64, stopAfterFirst: Bool,
                             progress: @Sendable (Double) -> Void) throws -> (first: Range<UInt64>?, count: UInt64) {
        let needle = [UInt8](literal.utf8)
        guard !needle.isEmpty && needle.count <= 65_536 else { throw MappedLogError.invalidQuery }
        // KMP retains the matched prefix across mappings, including code points crossing windows.
        var failure = [Int](repeating: 0, count: needle.count)
        var matched = 0
        for index in needle.indices.dropFirst() {
            while matched > 0 && needle[index] != needle[matched] { matched = failure[matched - 1] }
            if needle[index] == needle[matched] { matched += 1 }
            failure[index] = matched
        }
        matched = 0
        var count: UInt64 = 0
        var position = min(max(offset, contentStart), byteCount)
        while position < byteCount {
            try Task.checkCancellation()
            let result: Range<UInt64>? = try withWindow(at: position) { buffer in
                for byte in buffer {
                    while matched > 0 && byte != needle[matched] { matched = failure[matched - 1] }
                    if byte == needle[matched] { matched += 1 }
                    position += 1
                    if matched == needle.count {
                        count += 1
                        if stopAfterFirst { return (position - UInt64(needle.count))..<position }
                        matched = 0
                    }
                }
                return nil
            }
            progress(Double(position) / Double(max(byteCount, 1)))
            if let result { return (result, count) }
        }
        try Task.checkCancellation()
        progress(1)
        return (nil, count)
    }

    private func withWindow<T>(at offset: UInt64, limit: Int = windowSize,
                               _ body: (UnsafeRawBufferPointer) throws -> T) throws -> T {
        try Task.checkCancellation()
        try checkSource()
        let aligned = offset / UInt64(allocationPageSize) * UInt64(allocationPageSize)
        let delta = Int(offset - aligned)
        let length = min(Self.windowSize, min(limit + delta, Int(min(UInt64(Self.windowSize), byteCount - aligned))))
        guard length > delta else { return try body(UnsafeRawBufferPointer(start: nil, count: 0)) }
        let flags = hasStableSnapshot ? MAP_PRIVATE : MAP_PRIVATE | MAP_ANON
        let protection = hasStableSnapshot ? PROT_READ : PROT_READ | PROT_WRITE
        let pointer = mmap(nil, length, protection, flags, hasStableSnapshot ? descriptor : -1,
                           hasStableSnapshot ? off_t(aligned) : 0)
        guard pointer != MAP_FAILED, let pointer else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM) }
        defer { munmap(pointer, length) }
        if !hasStableSnapshot {
            var copied = 0
            while copied < length {
                try Task.checkCancellation()
                let read = pread(descriptor, pointer.advanced(by: copied), min(1_048_576, length - copied), off_t(aligned) + off_t(copied))
                if read < 0 && errno == EINTR { continue }
                guard read > 0 else { throw MappedLogError.changed }
                copied += read
            }
            try checkSource()
        }
        return try body(UnsafeRawBufferPointer(start: pointer.advanced(by: delta), count: length - delta))
    }

    private func checkSource() throws {
        guard !hasStableSnapshot else { return }
        var current = stat()
        guard fstat(descriptor, &current) == 0,
              current.st_size == initialStat.st_size,
              current.st_mtimespec.tv_sec == initialStat.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec == initialStat.st_mtimespec.tv_nsec else { throw MappedLogError.changed }
    }

    private static func decodePrefix(_ bytes: [UInt8], truncated: Bool) throws -> String {
        guard !bytes.contains(0) else { throw MappedLogError.invalidUTF8 }
        var end = bytes.count
        if truncated {
            let continuationStart = max(0, end - 3)
            while end > continuationStart {
                if let result = String(bytes: bytes[..<end], encoding: .utf8) { return result }
                end -= 1
            }
        }
        guard let result = String(bytes: bytes[..<end], encoding: .utf8) else {
            throw MappedLogError.invalidUTF8
        }
        return result
    }

    private struct Validator {
        var remaining = 0
        var lower: UInt8 = 0x80
        var upper: UInt8 = 0xbf
        mutating func consume(_ byte: UInt8) throws {
            if remaining > 0 {
                guard byte >= lower && byte <= upper else { throw MappedLogError.invalidUTF8 }
                remaining -= 1
                lower = 0x80
                upper = 0xbf
                return
            }
            switch byte {
            case 1...0x7f: break
            case 0xc2...0xdf: remaining = 1
            case 0xe0: remaining = 2; lower = 0xa0
            case 0xe1...0xec, 0xee...0xef: remaining = 2
            case 0xed: remaining = 2; upper = 0x9f
            case 0xf0: remaining = 3; lower = 0x90
            case 0xf1...0xf3: remaining = 3
            case 0xf4: remaining = 3; upper = 0x8f
            default: throw MappedLogError.invalidUTF8
            }
        }
    }
}
