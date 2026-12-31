import Foundation
#if WORKSPACE_STANDALONE
@main
struct WorkspaceSearchAssertions {
    static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw NSError(domain: name, code: 1) }
            checks += 1
        }
        let regex = SearchOptions(query: "(cat)", replacement: "$1!", regularExpression: true)
        let prepared = try WorkspaceSearchService.prepare(text: "cat cat", options: regex)
        try check(prepared.original == "cat cat" && prepared.replacement == "cat! cat!" && prepared.count == 2, "prepare replacement")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("a.txt")
        let second = directory.appendingPathComponent("b.txt")
        let third = directory.appendingPathComponent("c.md")
        let bytes = try EncodingService.encode("cat\r\ncat", encoding: .utf16BE, hasBOM: true)
        try bytes.write(to: first)
        try Data("cat".utf8).write(to: second)
        try Data("cat".utf8).write(to: third)
        let multiline = SearchOptions(query: "cat\ncat", replacement: "dog\n$0", regularExpression: true)
        let found = try await DirectorySearchService.search(directory: directory, options: multiline, suffixes: ["txt"])
        let multilineCount = try await WorkspaceSearchService.countDirectory(directory: directory, options: multiline, suffixes: ["txt"])
        let multilinePlan = try await WorkspaceSearchService.prepareDirectory(directory: directory, options: multiline, suffixes: ["txt"])
        try check(found.results.count == 1 && multilineCount.matches == 1 && multilinePlan.matchCount == 1, "logical multiline find/count/replace agree")
        let multilineSaved = try EncodingService.decode(multilinePlan.files[0].replacementData)
        try check(multilineSaved.text == "dog\r\ncat\r\ncat" && multilineSaved.encoding == .utf16BE && multilineSaved.hasBOM, "logical replacement uses original CRLF and encoding")
        for ending in ["\n", "\r\n", "\r"] {
            let raw = "😀" + ending + "cat" + ending + "tail" + ending
            let replacement = try WorkspaceSearchService.prepare(text: raw, options: SearchOptions(query: "^cat$", replacement: "dog\nmore", regularExpression: true))
            try check(replacement.count == 1 && replacement.replacement == "😀" + ending + "dog" + ending + "more" + ending + "tail" + ending, "anchors and inserted line endings")
            let boundary = try WorkspaceSearchService.prepare(text: raw, options: SearchOptions(query: "\\A|\\z", replacement: "!", regularExpression: true))
            try check(boundary.count == 2 && boundary.replacement == "!" + raw + "!", "absolute anchors and final newline")
        }
        let mixed = "😀\r\ncat\rtail\nlast\r\n"
        let mixedResult = try WorkspaceSearchService.prepare(text: mixed, options: SearchOptions(query: "cat\ntail", replacement: "dog", regularExpression: true))
        try check(mixedResult.count == 1 && mixedResult.replacement == "😀\r\ndog\nlast\r\n", "mixed unmatched endings and Unicode offsets preserved")
        let total = try await WorkspaceSearchService.countDirectory(directory: directory, options: regex)
        try check(total.matches == 4 && total.files == 3, "exact directory count")
        let plan = try await WorkspaceSearchService.prepareDirectory(directory: directory, options: regex, suffixes: ["txt"], excluding: [second])
        try check(plan.matchCount == 2 && plan.files.count == 1 && plan.excludedOpenFiles == 1, "folder filter and open exclusion")
        try check(try Data(contentsOf: first) == bytes, "preview does not write")
        let result = await WorkspaceSearchService.apply(plan, excluding: [])
        try check(result.replacedFiles == 1 && result.replacements == 2 && result.failures.isEmpty, "apply directory replacement")
        let saved = try EncodingService.decode(Data(contentsOf: first))
        try check(saved.text == "cat!\r\ncat!" && saved.encoding == .utf16BE && saved.hasBOM, "format preservation")
        let anchors = SearchOptions(query: "^", replacement: "\"", regularExpression: true)
        let tabPlan = try WorkspaceSearchService.prepare(text: "😀\n\n中", options: anchors)
        try check(tabPlan.count == 3 && tabPlan.replacement == "\"😀\n\"\n\"中", "open-tab preparation prefixes every line")
        let anchorFile = directory.appendingPathComponent("anchors.anchor")
        let anchorBytes = try EncodingService.encode("😀\r\n\r\n中", encoding: .utf16BE, hasBOM: true)
        try anchorBytes.write(to: anchorFile)
        let anchorCount = try await WorkspaceSearchService.countDirectory(directory: directory, options: anchors, suffixes: ["anchor"])
        try check(anchorCount.matches == 3 && anchorCount.files == 1, "directory zero-width anchor count")
        let anchorPlan = try await WorkspaceSearchService.prepareDirectory(directory: directory, options: anchors, suffixes: ["anchor"], excluding: [])
        try check(anchorPlan.matchCount == 3 && anchorPlan.files.count == 1, "directory anchor replacement preparation")
        try check(try Data(contentsOf: anchorFile) == anchorBytes, "anchor preview preserves original bytes")
        let anchorResult = await WorkspaceSearchService.apply(anchorPlan, excluding: [])
        try check(anchorResult.replacements == 3 && anchorResult.replacedFiles == 1 && anchorResult.failures.isEmpty, "directory anchor replacement apply")
        let anchorSaved = try EncodingService.decode(Data(contentsOf: anchorFile))
        try check(anchorSaved.text == "\"😀\r\n\"\r\n\"中" && anchorSaved.encoding == .utf16BE && anchorSaved.hasBOM, "anchor replacement preserves CRLF encoding and BOM")
        let stale = try await WorkspaceSearchService.prepareDirectory(directory: directory, options: regex, suffixes: ["txt"], excluding: [])
        try Data("external".utf8).write(to: first)
        let staleResult = await WorkspaceSearchService.apply(stale, excluding: [second])
        try check(staleResult.replacedFiles == 0 && staleResult.failures.count == 2, "stale and open exclusion at apply")
        try check(try String(contentsOf: first, encoding: .utf8) == "external", "external edits preserved")
        try Data(Array(repeating: "cat", count: 1500).joined(separator: " ").utf8).write(to: directory.appendingPathComponent("many.log"))
        let many = try await WorkspaceSearchService.countDirectory(directory: directory, options: regex, suffixes: ["log"])
        try check(many.matches == 1500 && many.files == 1, "count exceeds result display cap")
        let gated = directory.appendingPathComponent("gated")
        try FileManager.default.createDirectory(at: gated, withIntermediateDirectories: true)
        for name in ["one.txt", "two.txt"] { try Data("cat".utf8).write(to: gated.appendingPathComponent(name)) }
        let gatedPlan = try await WorkspaceSearchService.prepareDirectory(directory: gated, options: regex)
        actor Permission {
            var calls = 0
            func allowFirst() -> Bool { calls += 1; return calls == 1 }
        }
        let permission = Permission()
        let gatedResult = await WorkspaceSearchService.apply(gatedPlan, writePermission: { await permission.allowFirst() })
        try check(gatedResult.replacedFiles == 1 && gatedResult.failures.count == 1, "permission checked before each file commit")
        let gatedTexts = try gatedPlan.files.map { try String(contentsOf: $0.url, encoding: .utf8) }
        try check(gatedTexts.filter { $0 == "cat" }.count == 1 && gatedTexts.filter { $0 == "cat!" }.count == 1, "permission loss leaves remaining file unchanged")
        let denied = await WorkspaceSearchService.apply(gatedPlan, writePermission: { false })
        try check(denied.replacedFiles == 0 && denied.failures.count == 1, "permission denial writes no file")
        print("Workspace search assertions passed (\(checks) checks)")
    }
}
#endif
