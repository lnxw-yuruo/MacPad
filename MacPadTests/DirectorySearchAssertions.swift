import Foundation

#if DIRECTORY_STANDALONE
@main
struct DirectorySearchAssertions {
    static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw NSError(domain: name, code: 1) }
            checks += 1
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("😀\r\ncat CAT\r\nscatter".utf8).write(to: root.appendingPathComponent("one.TXT"))
        try Data("cat".utf8).write(to: root.appendingPathComponent("nested/two.md"))
        try Data([0xFF, 0x01, 0xDD]).write(to: root.appendingPathComponent("bad.txt"))
        try Data([0, 99, 97, 116]).write(to: root.appendingPathComponent("binary.txt"))
        try Data(repeating: 65, count: 8 * 1024 * 1024 + 1).write(to: root.appendingPathComponent("big.txt"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.txt"), withDestinationURL: root.appendingPathComponent("one.TXT"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("cycle"), withDestinationURL: root)
        let options = SearchOptions(query: "cat", wholeWord: true)
        let report = try await DirectorySearchService.search(directory: root, options: options, suffixes: [".txt"])
        try check(report.results.count == 2, "suffix and symlink filters")
        try check(report.scannedFiles == 1 && report.skippedFiles == 3, "scan accounting")
        try check(report.results[0].range == NSRange(location: 3, length: 3), "normalized UTF16 range")
        try check(report.results[0].line == 2 && report.results[0].preview == "cat CAT", "line preview")
        let recursive = try await DirectorySearchService.search(directory: root, options: options)
        try check(recursive.results.count == 3 && recursive.scannedFiles == 2, "recursive directory")
        let limited = try await DirectorySearchService.search(directory: root, options: options, maxResults: 1)
        try check(limited.results.count == 1 && limited.truncated, "bounded results")
        let exact = try await DirectorySearchService.search(directory: root, options: options, suffixes: ["txt"], maxResults: 2)
        try check(exact.results.count == 2 && !exact.truncated, "exact cap has no omitted results")
        let caseMatch = try await DirectorySearchService.search(directory: root, options: SearchOptions(query: "CAT", caseSensitive: true))
        try check(caseMatch.results.count == 1, "case sensitive query")
        do {
            _ = try await DirectorySearchService.search(directory: root, options: SearchOptions(query: "[", regularExpression: true))
            throw NSError(domain: "invalid regex accepted", code: 1)
        } catch is CocoaError { checks += 1 }
        let task = Task {
            try Task.checkCancellation()
            return try await DirectorySearchService.search(directory: root, options: options)
        }
        task.cancel()
        do { _ = try await task.value; throw NSError(domain: "cancel ignored", code: 1) }
        catch is CancellationError { checks += 1 }
        let empty = try await DirectorySearchService.search(directory: root, options: SearchOptions())
        try check(empty.results.isEmpty && empty.scannedFiles == 0, "empty query")
        let anchorFile = root.appendingPathComponent("anchors.anchor")
        try EncodingService.encode("😀\r\n\r\n中", encoding: .utf16BE, hasBOM: true).write(to: anchorFile)
        let caret = try await DirectorySearchService.search(directory: root, options: SearchOptions(query: "^", regularExpression: true), suffixes: ["anchor"])
        try check(caret.results.map(\.range) == [0, 3, 4].map { NSRange(location: $0, length: 0) }, "directory caret normalized UTF16 offsets")
        try check(caret.results.map(\.line) == [1, 2, 3] && caret.results.map(\.preview) == ["😀", "", "中"], "directory caret line numbers and blank preview")
        let dollar = try await DirectorySearchService.search(directory: root, options: SearchOptions(query: "$", regularExpression: true), suffixes: ["anchor"])
        try check(dollar.results.map(\.range) == [2, 3, 5].map { NSRange(location: $0, length: 0) }, "directory dollar normalized UTF16 offsets")
        try check(dollar.results.map(\.line) == [1, 2, 3], "directory dollar line numbers")
        print("Directory search assertions passed (\(checks) checks)")
    }
}

#endif
