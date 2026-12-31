import Foundation

struct WorkspaceTextReplacement {
    let original: String
    let replacement: String
    let count: Int
}
struct DirectoryFileReplacement {
    let url: URL
    let originalData: Data
    let replacementData: Data
    let count: Int
}
struct DirectoryReplacementPlan {
    var files: [DirectoryFileReplacement] = []
    var matchCount = 0
    var matchingFiles = 0
    var skippedFiles = 0
    var excludedOpenFiles = 0
}
struct DirectoryReplacementReport {
    var replacedFiles = 0
    var replacements = 0
    var failures: [String] = []
}

struct DirectoryMatchCount {
    let matches: Int
    let files: Int
    let skippedFiles: Int
}

enum WorkspaceSearchService {
    static func prepare(text: String, options: SearchOptions) throws -> WorkspaceTextReplacement {
        try Task.checkCancellation()
        guard !options.query.isEmpty else { return WorkspaceTextReplacement(original: text, replacement: text, count: 0) }
        let logical = LineEnding.lf.normalize(text)
        let source = text as NSString
        // A CRLF removes one UTF-16 unit. Record only those boundaries so unchanged
        // spans can be copied verbatim, including mixed endings and surrogate pairs.
        var collapsedBoundaries: [Int] = []
        var rawOffset = 0
        var logicalOffset = 0
        var previousCR = false
        for unit in text.utf16 {
            if rawOffset % 65536 == 0 { try Task.checkCancellation() }
            if unit == 10 && previousCR {
                collapsedBoundaries.append(logicalOffset)
            } else { logicalOffset += 1 }
            previousCR = unit == 13
            rawOffset += 1
        }
        func rawBoundary(_ offset: Int) -> Int {
            var lower = 0
            var upper = collapsedBoundaries.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if collapsedBoundaries[middle] <= offset { lower = middle + 1 } else { upper = middle }
            }
            return offset + lower
        }
        let regex = try SearchService.expression(options)
        let template = options.regularExpression ? options.replacement : NSRegularExpression.escapedTemplate(for: options.replacement)
        let ending: LineEnding = text.utf16.contains(13) || text.utf16.contains(10) ? LineEnding.detect(in: text) : .lf
        let output = NSMutableString(string: "")
        var position = 0
        var count = 0
        try SearchService.enumerate(regex, in: logical, options: options, range: NSRange(location: 0, length: (logical as NSString).length)) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            let start = rawBoundary(match.range.location)
            let end = rawBoundary(NSMaxRange(match.range))
            output.append(source.substring(with: NSRange(location: position, length: start - position)))
            let replacement = regex.replacementString(for: match, in: logical, offset: 0, template: template)
            output.append(ending.normalize(replacement))
            position = end
            count += 1
        }
        try Task.checkCancellation()
        guard count > 0 else { return WorkspaceTextReplacement(original: text, replacement: text, count: 0) }
        output.append(source.substring(from: position))
        return WorkspaceTextReplacement(original: text, replacement: output as String, count: count)
    }

    static func prepareDirectory(directory: URL, options: SearchOptions, suffixes: [String] = [], excluding: Set<URL> = []) async throws -> DirectoryReplacementPlan {
        try Task.checkCancellation()
        _ = try SearchService.matches(in: "", options: options)
        guard !options.query.isEmpty else { return DirectoryReplacementPlan() }
        let worker = Task.detached(priority: .userInitiated) {
            try prepareFiles(directory: directory, options: options, suffixes: suffixes, excluding: excluding, countOnly: false)
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }

    static func countDirectory(directory: URL, options: SearchOptions, suffixes: [String] = []) async throws -> DirectoryMatchCount {
        try Task.checkCancellation()
        _ = try SearchService.matches(in: "", options: options)
        guard !options.query.isEmpty else { return DirectoryMatchCount(matches: 0, files: 0, skippedFiles: 0) }
        let worker = Task.detached(priority: .userInitiated) {
            try prepareFiles(directory: directory, options: options, suffixes: suffixes, excluding: [], countOnly: true)
        }
        let summary = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        return DirectoryMatchCount(matches: summary.matchCount, files: summary.matchingFiles, skippedFiles: summary.skippedFiles)
    }

    private static func canonical(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    private static func prepareFiles(directory: URL, options: SearchOptions, suffixes: [String], excluding: Set<URL>, countOnly: Bool) throws -> DirectoryReplacementPlan {
        let root = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard root.isDirectory == true, root.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
        let filters = Set(suffixes.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". \n\t")) }.filter { !$0.isEmpty })
        let excluded = Set(excluding.map(canonical))
        var plan = DirectoryReplacementPlan()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let entries = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys), errorHandler: { _, _ in
            plan.skippedFiles += 1
            return true
        }) else { throw CocoaError(.fileReadUnknown) }
        var stagedBytes = 0
        let maximumBytes = 8 * 1024 * 1024
        for case let url as URL in entries {
            try Task.checkCancellation()
            let values: URLResourceValues
            do { values = try url.resourceValues(forKeys: keys) }
            catch { plan.skippedFiles += 1; continue }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            guard filters.isEmpty || filters.contains(url.pathExtension.lowercased()) else { continue }
            if excluded.contains(canonical(url)) { plan.excludedOpenFiles += 1; continue }
            guard let size = values.fileSize, size <= maximumBytes else { plan.skippedFiles += 1; continue }
            let data: Data
            let decoded: DecodedText
            do {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
                guard data.count <= maximumBytes else { plan.skippedFiles += 1; continue }
                decoded = try EncodingService.decode(data)
                guard !decoded.text.contains("\0") else { plan.skippedFiles += 1; continue }
            } catch { plan.skippedFiles += 1; continue }
            if countOnly {
                let count = try SearchService.count(in: LineEnding.lf.normalize(decoded.text), options: options)
                plan.matchCount += count
                if count > 0 { plan.matchingFiles += 1 }
                continue
            }
            let replacement = try prepare(text: decoded.text, options: options)
            try Task.checkCancellation()
            guard replacement.count > 0 else { continue }
            let encoded = try EncodingService.encode(replacement.replacement, encoding: decoded.encoding, hasBOM: decoded.hasBOM)
            stagedBytes += data.count + encoded.count
            guard stagedBytes <= 256 * 1024 * 1024 else {
                throw CocoaError(.fileReadTooLarge, userInfo: [NSLocalizedDescriptionKey: "替换预览超过 256 MiB，请缩小目录或添加后缀过滤。"])
            }
            plan.files.append(DirectoryFileReplacement(url: canonical(url), originalData: data, replacementData: encoded, count: replacement.count))
            plan.matchCount += replacement.count
            plan.matchingFiles += 1
        }
        return plan
    }

    /// Recheck write entitlement for each file before revalidating its preview bytes and committing.
    /// Denial stops the remaining plan; previously completed files stay reported.
    static func apply(_ plan: DirectoryReplacementPlan, excluding: Set<URL> = [],
                      writePermission: @escaping @Sendable () async -> Bool = { true }) async -> DirectoryReplacementReport {
        let worker = Task.detached(priority: .userInitiated) {
            var report = DirectoryReplacementReport()
            let excluded = Set(excluding.map(canonical))
            for file in plan.files {
                if Task.isCancelled { report.failures.append("操作已取消，剩余文件尚未替换。"); break }
                do {
                    guard await writePermission() else {
                        report.failures.append("写入权限已失效，剩余文件尚未替换。")
                        break
                    }
                    try Task.checkCancellation()
                    guard !excluded.contains(canonical(file.url)) else {
                        throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "文件已在编辑器中打开，请使用全部标签替换。"])
                    }
                    let values = try file.url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize == file.originalData.count else { throw CocoaError(.fileWriteFileExists) }
                    let handle = try FileHandle(forReadingFrom: file.url)
                    let current: Data
                    do { current = try handle.read(upToCount: file.originalData.count + 1) ?? Data(); try handle.close() }
                    catch { try? handle.close(); throw error }
                    guard current == file.originalData else {
                        throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "文件在预览后发生变化，已跳过。"])
                    }
                    try Task.checkCancellation()
                    try file.replacementData.write(to: file.url, options: .atomic)
                    report.replacedFiles += 1
                    report.replacements += file.count
                } catch { report.failures.append("\(file.url.path)\n\(error.localizedDescription)") }
            }
            return report
        }
        return await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
    }
}
