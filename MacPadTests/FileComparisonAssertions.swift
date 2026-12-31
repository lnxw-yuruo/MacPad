import Foundation
#if !COMPARISON_STANDALONE
@testable import MacPad
#endif
#if COMPARISON_STANDALONE
@main struct ComparisonAssertions {
    static func main() async throws { try await runFileComparisonAssertions() }
}
#endif

func runFileComparisonAssertions() async throws {
    var checks = 0
    func check(_ value: Bool, _ name: String) throws {
        guard value else { throw NSError(domain: name, code: 1) }; checks += 1
    }
    func rejects(_ name: String, _ body: () throws -> Void) throws {
        do { try body() } catch { checks += 1; return }
        throw NSError(domain: "Expected rejection: \(name)", code: 1)
    }
    let empty = try FileComparisonService.compare(left: "", right: "")
    try check(empty.hunks.isEmpty && empty.rows.isEmpty, "empty inputs")
    let inserted = try FileComparisonService.compare(left: "a\nc\n", right: "a\nb\nc\n")
    try check(inserted.hunks.count == 1 && inserted.rows.count == 3 && inserted.rows[1].kind == .added, "aligned insertion")
    let deleted = try FileComparisonService.compare(left: "a\nb\nc", right: "a\nc")
    try check(deleted.rows[1].kind == .deleted, "aligned deletion")
    let endings = try FileComparisonService.compare(left: "a\r\nb\r", right: "a\nb\n")
    try check(endings.hunks.isEmpty && endings.leftLines[0].range.length == 3, "newline style ignored with raw ranges")
    let eof = try FileComparisonService.compare(left: "a", right: "a\n")
    try check(eof.hunks.count == 1, "EOF newline detected")
    let unicode = try FileComparisonService.compare(left: "😀é👨‍👩‍👧", right: "😀e\u{301}👨‍👩‍👧")
    try check(unicode.hunks.count == 1 && unicode.rows[0].leftHighlights == [NSRange(location: 2, length: 1)] && unicode.rows[0].rightHighlights == [NSRange(location: 2, length: 2)], "canonical forms differ with composed safe highlights")
    let fixtures = [("", "x"), ("x", ""), ("x\nx\ny\nx", "x\ny\nx\nx"), ("a\nb\nc", "z\nb\nd\n"), ("\n", ""), ("a\r\nb", "a\rc\r"), ("😀\ne\u{301}", "é\n😀\n")]
    for (originalLeft, originalRight) in fixtures {
        for direction in [FileComparisonDirection.leftToRight, .rightToLeft] {
            var left = originalLeft, right = originalRight
            for _ in 0..<20 {
                let result = try FileComparisonService.compare(left: left, right: right)
                if result.hunks.isEmpty { break }
                let edit = try FileComparisonService.edit(result: result, hunk: 0, direction: direction, currentLeft: left, currentRight: right)
                if direction == .leftToRight { right = (right as NSString).replacingCharacters(in: edit.range, with: edit.replacement) }
                else { left = (left as NSString).replacingCharacters(in: edit.range, with: edit.replacement) }
            }
            try check(try FileComparisonService.compare(left: left, right: right).hunks.isEmpty, "all blocks converge \(originalLeft.debugDescription) / \(originalRight.debugDescription)")
        }
    }
    try rejects("canonical stale text") { _ = try FileComparisonService.edit(result: unicode, hunk: 0, direction: .leftToRight, currentLeft: "😀e\u{301}👨‍👩‍👧", currentRight: unicode.rightText) }
    try rejects("too many lines") { _ = try FileComparisonService.compare(left: String(repeating: "\n", count: 200_001), right: "") }
    try rejects("byte limit") { _ = try FileComparisonService.compare(left: String(repeating: "a", count: 8 * 1024 * 1024 + 1), right: "") }
    // Large distributed edits must retain unchanged islands after the Myers trace budget.
    let distributedLeft = (0..<1800).map { "    \"field\($0)\": \"old\"," }.joined(separator: "\n")
    let distributedRight = (0..<1800).map { $0 % 3 == 0 ? "    \"field\($0)\": \"new\"," : "    \"field\($0)\": \"old\"," }.joined(separator: "\n")
    let distributed = try FileComparisonService.compare(left: distributedLeft, right: distributedRight)
    try check(distributed.hunks.count == 600 && distributed.rows.filter { $0.kind == .equal }.count == 1200,
              "distributed edits preserve every equal island instead of a whole-tail coarse block")
    try check(!distributed.isCoarse, "anchors resolve distributed edits precisely within budget")
    let separateEdits = try FileComparisonService.compare(left: "name=old; port=8000; mode=off", right: "name=new; port=8000; mode=on")
    let spans = separateEdits.rows[0]
    try check(spans.leftHighlights.count == 2 && spans.rightHighlights.count == 2,
              "inline differences remain separate across an unchanged field")
    let unchangedPort = ("name=old; port=8000; mode=off" as NSString).range(of: "port=8000")
    try check(spans.leftHighlights.allSatisfy { NSIntersectionRange($0, unchangedPort).length == 0 },
              "inline highlighting excludes unchanged fields between edits")
    let adjacent = try FileComparisonService.compare(
        left: "{\n    \"ExperimentKey\": \"uid\",\n    \"FeedTimeoutMs\": 400\n}",
        right: "{\n    \"FilterV2MaxConcurrentRequests\": 8,\n    \"ExperimentKey\": \"pid\",\n    \"FeedTimeoutMs\": 400\n}")
    try check(adjacent.rows.contains { $0.kind == .added && $0.leftLine == nil && $0.rightLine == 1 },
              "inserted field has a gap instead of pairing with the next changed field")
    try check(adjacent.rows.contains { $0.kind == .changed && $0.leftLine == 1 && $0.rightLine == 2 },
              "similar changed fields remain aligned after an adjacent insertion")
    try check(adjacent.rows.contains { $0.kind == .equal && $0.leftLine == 2 && $0.rightLine == 3 },
              "unchanged fields realign immediately after adjacent changes")
    for direction in [FileComparisonDirection.leftToRight, .rightToLeft] {
        var target = direction == .leftToRight ? distributedRight : distributedLeft
        for index in distributed.hunks.indices.reversed() {
            let edit = try FileComparisonService.edit(result: distributed, hunk: index, direction: direction,
                currentLeft: distributedLeft, currentRight: distributedRight)
            target = (target as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        try check(target.utf8.elementsEqual((direction == .leftToRight ? distributedLeft : distributedRight).utf8),
                  "all fine blocks reproduce the source in either direction")
    }
    let repeatedLeft = (0..<700).map { "    \"section\($0)\": {\n        \"enabled\": false,\n        \"count\": 10\n    }," }.joined(separator: "\n")
    let repeatedRight = repeatedLeft.replacingOccurrences(of: "false", with: "true")
    let repeated = try FileComparisonService.compare(left: repeatedLeft, right: repeatedRight)
    try check(repeated.hunks.count == 700 && !repeated.isCoarse,
              "repeated JSON delimiters and values retain independent section edits")
    let lowFrequency = try FileComparisonService.compare(left: "old1\na\nold2\nb\na\nb\nold3", right: "new1\na\nnew2\nb\na\nb\nnew3")
    try check(lowFrequency.hunks.count == 3 && lowFrequency.rows.filter { $0.kind == .equal }.count == 4,
              "repeated common lines remain ordered when no unique anchor exists")
    let emojiEdits = try FileComparisonService.compare(left: "😀 before e\u{301} middle 👨‍👩‍👧 after", right: "😀 BEFORE é middle 👨‍👩‍👧 AFTER")
    let emojiRow = emojiEdits.rows[0]
    for (text, ranges) in [(emojiEdits.leftText, emojiRow.leftHighlights), (emojiEdits.rightText, emojiRow.rightHighlights)] {
        var boundaries = Set([0]), offset = 0
        for character in text { offset += String(character).utf16.count; boundaries.insert(offset) }
        try check(ranges.count >= 3 && ranges.allSatisfy { boundaries.contains($0.location) && boundaries.contains(NSMaxRange($0)) },
                  "multiple inline spans remain on composed character boundaries")
        let middle = (text as NSString).range(of: "middle 👨‍👩‍👧")
        try check(ranges.allSatisfy { NSIntersectionRange($0, middle).length == 0 }, "unchanged Unicode middle remains unhighlighted")
    }
    let spaced = try FileComparisonService.compare(left: "  name = 1\n", right: "\tname = 1\n")
    try check(spaced.hunks.count == 1, "indentation remains a visible difference in exact comparison")
    let anchorsWithEOF = try FileComparisonService.compare(left: "old\nanchor\ntail", right: "new\nanchor\ntail\n")
    try check(anchorsWithEOF.hunks.count == 2, "anchored comparison still detects a final newline separately")
    let partialLeft = (0..<5000).map { "left\($0)" }.joined(separator: "\n") + "\nSHARED_ISLAND\nleft final"
    let partialRight = (0..<5000).map { "right\($0)" }.joined(separator: "\n") + "\nSHARED_ISLAND\nright final"
    let partial = try FileComparisonService.compare(left: partialLeft, right: partialRight)
    try check(partial.isCoarse && partial.hunks.count == 2 && partial.rows.contains { $0.kind == .equal },
              "a coarse gap cannot swallow a later shared island or precise edit")
    let repeatedRun = Array(repeating: "    },", count: 1000).joined(separator: "\n")
    let movedMarker = try FileComparisonService.compare(left: "left edge\n" + repeatedRun + "\nunique marker\nleft end",
        right: "right edge\nunique marker\n" + repeatedRun + "\nright end")
    try check(movedMarker.rows.filter { $0.kind == .equal }.count == 1000 && !movedMarker.isCoarse,
              "a moved unique line cannot hide a longer repeated unchanged run")
    for headCount in [40, 150] {
        let leftHead = (0..<headCount).map { "left head \($0)" }.joined(separator: "\n")
        let rightHead = (0..<headCount).map { "right head \($0)" }.joined(separator: "\n")
        let movedAfterChanges = try FileComparisonService.compare(left: leftHead + "\n" + repeatedRun + "\nunique marker\nleft end",
            right: rightHead + "\nunique marker\n" + repeatedRun + "\nright end")
        try check(movedAfterChanges.rows.filter { $0.kind == .equal }.count == 1000 && !movedAfterChanges.isCoarse,
                  "sparse anchors cannot preempt an affordable precise repeated-run comparison")
    }
    let manyLeft = (0..<5000).map { "left\($0)" }.joined(separator: "\n")
    let manyRight = (0..<5000).map { "right\($0)" }.joined(separator: "\n")
    let coarse = try FileComparisonService.compare(left: manyLeft, right: manyRight)
    try check(coarse.isCoarse && coarse.hunks.count == 1 && coarse.rows.allSatisfy { $0.kind != .equal }, "complex inputs honestly fall back")
    let merge = try FileComparisonService.edit(result: coarse, hunk: 0, direction: .rightToLeft, currentLeft: manyLeft, currentRight: manyRight)
    try check((manyLeft as NSString).replacingCharacters(in: merge.range, with: merge.replacement).utf8.elementsEqual(manyRight.utf8), "coarse block merge uses complete source")
    try rejects("invalid block") { _ = try FileComparisonService.edit(result: unicode, hunk: 99, direction: .leftToRight, currentLeft: unicode.leftText, currentRight: unicode.rightText) }
    let boundary = try FileComparisonService.compare(left: String(repeating: "\n", count: 200_000), right: "")
    try check(boundary.leftLines.count == 200_000 && boundary.rows.count == 200_000, "line budget boundary supported")
    let longLine = try FileComparisonService.compare(left: String(repeating: "a", count: 40_000), right: String(repeating: "b", count: 40_000))
    try check(longLine.rows[0].leftHighlights == [NSRange(location: 0, length: 40_000)], "long body highlights bounded fallback")
    var seed: UInt64 = 0x1234
    func next(_ limit: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 32) % UInt64(limit))
    }
    let words = ["a", "b", "c", "😀", "e\u{301}", "é", ""]
    func sample() -> String {
        let parts = (0..<next(18)).map { _ in words[next(words.count)] }
        return parts.joined(separator: "\n") + (next(2) == 0 ? "" : "\n")
    }
    for _ in 0..<200 {
        let a = sample(), b = sample()
        let result = try FileComparisonService.compare(left: a, right: b)
        try check(result.rows.compactMap(\.leftLine) == Array(result.leftLines.indices) && result.rows.compactMap(\.rightLine) == Array(result.rightLines.indices), "every source line occurs exactly once in order")
        for direction in [FileComparisonDirection.leftToRight, .rightToLeft] {
            var target = direction == .leftToRight ? b : a
            for hunk in result.hunks.indices.reversed() {
                // Apply stable original ranges from bottom to top, preserving the byte-exact check.
                let edit = try FileComparisonService.edit(result: result, hunk: hunk, direction: direction, currentLeft: a, currentRight: b)
                target = (target as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            }
            let source = direction == .leftToRight ? a : b
            try check(target.utf8.elementsEqual(source.utf8), "random block application reproduces source bytes")
        }
    }
    let task = Task.detached {
        withUnsafeCurrentTask { $0?.cancel() }
        return try FileComparisonService.compare(left: manyLeft, right: manyRight)
    }
    do { _ = try await task.value; throw NSError(domain: "Expected cancellation", code: 1) }
    catch is CancellationError { checks += 1 }
    print("File comparison assertions passed: \(checks)")
}
