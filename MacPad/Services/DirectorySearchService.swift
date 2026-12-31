import Foundation

struct DirectorySearchResult: Identifiable {
    let id = UUID()
    let url: URL
    /// UTF-16 range in LF-normalized editor text.
    let range: NSRange
    let line: Int
    let preview: String
}

struct DirectorySearchReport {
    var results: [DirectorySearchResult] = []
    var scannedFiles = 0
    var skippedFiles = 0
    var truncated = false
}

enum DirectorySearchService {
    static func search(directory: URL, options: SearchOptions, suffixes: [String] = [], maxResults: Int = 1000,
                       progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> DirectorySearchReport {
        try Task.checkCancellation()
        // Validate before touching the directory, including an empty directory.
        _ = try SearchService.matches(in: "", options: options)
        guard !options.query.isEmpty else { return DirectorySearchReport() }
        let worker = Task.detached(priority: .userInitiated) {
            try scan(directory: directory, options: options, suffixes: suffixes,
                     limit: min(1000, max(1, maxResults)), progress: progress)
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }

    private static func scan(directory: URL, options: SearchOptions, suffixes: [String], limit: Int,
                             progress: @Sendable (Int) -> Void) throws -> DirectorySearchReport {
        let rootValues = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSLocalizedDescriptionKey: "Choose a directory that is not a symbolic link."])
        }
        let filters = Set(suffixes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty })
        var report = DirectorySearchReport()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys, errorHandler: { _, _ in
            report.skippedFiles += 1
            return true
        }) else { throw CocoaError(.fileReadUnknown) }
        let maximumBytes = 8 * 1024 * 1024
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            let values: URLResourceValues
            do { values = try url.resourceValues(forKeys: Set(keys)) }
            catch { report.skippedFiles += 1; continue }
            if values.isSymbolicLink == true { continue }
            guard values.isRegularFile == true else { continue }
            guard filters.isEmpty || filters.contains(url.pathExtension.lowercased()) else { continue }
            guard let size = values.fileSize, size <= maximumBytes else { report.skippedFiles += 1; continue }
            let text: String
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                // Bound reads even if a file grows after its metadata was checked.
                let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
                guard data.count <= maximumBytes else { report.skippedFiles += 1; continue }
                let decoded = try EncodingService.decode(data)
                guard !decoded.text.contains("\0") else { report.skippedFiles += 1; continue }
                text = LineEnding.lf.normalize(decoded.text)
            } catch { report.skippedFiles += 1; continue }
            try Task.checkCancellation()
            report.scannedFiles += 1
            progress(report.scannedFiles)
            let matches = try SearchService.matches(in: text, options: options, limit: limit - report.results.count + 1)
            try Task.checkCancellation()
            let source = text as NSString
            var lineStarts = [0]
            for (offset, codeUnit) in text.utf16.enumerated() where codeUnit == 10 { lineStarts.append(offset + 1) }
            for range in matches {
                try Task.checkCancellation()
                var lower = 0
                var upper = lineStarts.count
                while lower < upper {
                    let middle = (lower + upper) / 2
                    if lineStarts[middle] <= range.location { lower = middle + 1 } else { upper = middle }
                }
                let lineRange = source.lineRange(for: NSRange(location: range.location, length: 0))
                let preview = String(source.substring(with: lineRange).trimmingCharacters(in: .newlines).prefix(240))
                if report.results.count == limit {
                    report.truncated = true
                    return report
                }
                report.results.append(DirectorySearchResult(url: url, range: range, line: lower, preview: preview))
            }
        }
        return report
    }
}
