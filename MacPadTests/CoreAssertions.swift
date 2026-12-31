import Foundation
#if !CORE_STANDALONE
@testable import MacPad
#endif
#if CORE_STANDALONE
@main
struct CoreAssertions {
    static func main() throws { try runCoreAssertions() }
}
#endif

func runCoreAssertions() throws {
    var checks = 0
    func check(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
        guard try condition() else { throw NSError(domain: name, code: 1) }
        checks += 1
    }
    func rejects(_ name: String, _ body: () throws -> Void) throws {
        do { try body() } catch { checks += 1; return }
        throw NSError(domain: "Expected failure: \(name)", code: 1)
    }
    for encoding in TextEncoding.allCases {
        let text = encoding == .latin1 ? "café\r\n" : "中文 café 😀\r\n"
        let data = try EncodingService.encode(text, encoding: encoding, hasBOM: true)
        let decoded = try EncodingService.decode(data, encoding: encoding)
        try check(decoded.text == text, "encoding roundtrip \(encoding)")
        try check(decoded.lineEnding == .crlf, "newline preserved")
    }
    try rejects("invalid UTF8") { _ = try EncodingService.decode(Data([0xC3, 0x28]), encoding: .utf8) }
    try rejects("unpaired UTF16") { _ = try EncodingService.decode(Data([0x00, 0xD8]), encoding: .utf16LE) }
    try rejects("lossy Latin1") { _ = try EncodingService.encode("中文", encoding: .latin1) }
    let bom = try EncodingService.decode(Data([0xEF, 0xBB, 0xBF, 65]))
    try check(bom.hasBOM && bom.encoding == .utf8BOM && bom.text == "A", "BOM detection")
    try check(LineEnding.crlf.normalize("a\rb\nc\r\nd") == "a\r\nb\r\nc\r\nd", "newline conversion")
    try check(LineEnding.detect(in: "single line") == .lf, "default LF for no newline")
    let utf16NoBOM = try EncodingService.encode("中文", encoding: .utf16LE)
    try check(try EncodingService.decode(utf16NoBOM, encoding: .utf16LE).hasBOM == false, "UTF16 no BOM preserved")
    try rejects("ambiguous legacy data") { _ = try EncodingService.decode(Data([0xE9])) }
    let lookbehind = SearchOptions(query: "(?<=a)b", replacement: "X", regularExpression: true)
    try check(try SearchService.replacement(in: "ab", range: NSRange(location: 1, length: 1), options: lookbehind) == "X", "replacement preserves regex context")
    try check(try SearchService.matches(in: "cafe\u{301}", options: SearchOptions(query: "cafe", wholeWord: true)).isEmpty, "whole word combining mark")
    let contextReplacement = SearchOptions(query: "(?<=(a))b(?=(c))", replacement: "$1$2", regularExpression: true)
    try check(try SearchService.replacement(in: "abc", range: NSRange(location: 1, length: 1), options: contextReplacement) == "ac", "full-context replacement capture groups")
    let scanOptions = SearchOptions(query: "cat", wholeWord: true)
    let forwardScan = try SearchService.findAndCount(in: "😀 cat CAT", options: scanOptions, from: 6)
    try check(forwardScan.range == NSRange(location: 7, length: 3) && forwardScan.count == 2, "constant memory forward scan")
    let backwardsScan = try SearchService.findAndCount(in: "😀 cat CAT", options: scanOptions, from: 3, backwards: true)
    try check(backwardsScan.range == NSRange(location: 7, length: 3) && backwardsScan.count == 2, "constant memory backward wrapping scan")
    var noWrapOptions = scanOptions
    noWrapOptions.wrapAround = false
    let noWrapScan = try SearchService.findAndCount(in: "😀 cat CAT", options: noWrapOptions, from: 10)
    try check(noWrapScan.range == nil && noWrapScan.count == 2, "constant memory no wrapping scan")
    try rejects("invalid regex scan") { _ = try SearchService.findAndCount(in: "a", options: SearchOptions(query: "[", regularExpression: true), from: 0) }
    let source = "😀 cat scatter CAT 中文"
    let options = SearchOptions(query: "cat", wholeWord: true)
    let matches = try SearchService.matches(in: source, options: options)
    try check(matches == [NSRange(location: 3, length: 3), NSRange(location: 15, length: 3)], "UTF16 word ranges")
    try check(try SearchService.find(in: source, options: options, from: 18) == matches.first, "wrap find")
    try check(try SearchService.find(in: source, options: options, from: 3, backwards: true) == matches.last, "backward wrap")
    try check(try SearchService.matches(in: "a a a", options: SearchOptions(query: "a"), limit: 2).count == 2, "bounded matching")
    try check(try SearchService.matches(in: "a", options: SearchOptions(query: "a"), limit: 0).isEmpty, "zero match limit")
    try check(try SearchService.count(in: "a a a", options: SearchOptions(query: "a")) == 3, "count without collecting ranges")
    let regex = SearchOptions(query: "(cat)", replacement: "$1!", regularExpression: true)
    try check(try SearchService.replaceAll(in: "cat cat", options: regex).text == "cat! cat!", "capture replacement")
    let literal = SearchOptions(query: "cat", replacement: "$1\\")
    try check(try SearchService.replaceAll(in: "cat", options: literal).text == "$1\\", "literal replacement")
    try rejects("invalid regex") { _ = try SearchService.matches(in: "a", options: SearchOptions(query: "[", regularExpression: true)) }
    let numericLines = (1...8).map { String($0 * 111) }
    let prefixOptions = SearchOptions(query: "^", replacement: "\"", regularExpression: true, wrapAround: false)
    let prefixed = try SearchService.replaceAll(in: numericLines.joined(separator: "\n"), options: prefixOptions)
    try check(prefixed.count == 8 && prefixed.text == numericLines.map { "\"" + $0 }.joined(separator: "\n"), "regex caret prefixes all eight numeric lines")
    for separator in ["\n", "\r\n", "\r"] {
        let text = "😀中" + separator + separator + "Ab"
        let secondStart = 3 + (separator as NSString).length
        let lastStart = secondStart + (separator as NSString).length
        let starts = [0, secondStart, lastStart].map { NSRange(location: $0, length: 0) }
        let ends = [3, secondStart, lastStart + 2].map { NSRange(location: $0, length: 0) }
        let dollarOptions = SearchOptions(query: "$", replacement: "!", regularExpression: true, wrapAround: false)
        try check(try SearchService.matches(in: text, options: prefixOptions) == starts, "caret UTF16 line ranges \(separator.debugDescription)")
        try check(try SearchService.count(in: text, options: prefixOptions) == 3, "caret exact count")
        try check(try SearchService.matches(in: text, options: prefixOptions, limit: 2) == Array(starts.prefix(2)), "bounded zero-width line matches")
        let forward = try SearchService.findAndCount(in: text, options: prefixOptions, from: 1)
        try check(forward.range == starts[1] && forward.count == 3, "caret forward find and count")
        let backward = try SearchService.findAndCount(in: text, options: prefixOptions, from: lastStart, backwards: true)
        try check(backward.range == starts[1] && backward.count == 3, "caret backward find and count")
        try check(try SearchService.find(in: text, options: prefixOptions, from: lastStart + 1) == nil, "caret forward no wrap")
        try check(try SearchService.find(in: text, options: prefixOptions, from: 0, backwards: true) == nil, "caret backward no wrap")
        var wrapOptions = prefixOptions
        wrapOptions.wrapAround = true
        try check(try SearchService.find(in: text, options: wrapOptions, from: lastStart + 1) == starts.first, "caret forward wrap")
        try check(try SearchService.find(in: text, options: wrapOptions, from: 0, backwards: true) == starts.last, "caret backward wrap")
        try check(try SearchService.matches(in: text, options: dollarOptions) == ends, "dollar UTF16 line ranges")
        try check(try SearchService.count(in: text, options: dollarOptions) == 3, "dollar exact count")
        let dollarForward = try SearchService.findAndCount(in: text, options: dollarOptions, from: 4)
        let dollarBackward = try SearchService.findAndCount(in: text, options: dollarOptions, from: lastStart + 2, backwards: true)
        try check(dollarForward.range == ends[1] && dollarForward.count == 3, "dollar forward find and count")
        try check(dollarBackward.range == ends[1] && dollarBackward.count == 3, "dollar backward find and count")
        let suffix = try SearchService.replaceAll(in: text, options: dollarOptions)
        try check(suffix.count == 3 && suffix.text == "😀中!" + separator + "!" + separator + "Ab!", "dollar appends each line including blank line")
        let blankOptions = SearchOptions(query: "^$", replacement: "blank", regularExpression: true)
        try check(try SearchService.matches(in: text, options: blankOptions) == [starts[1]], "caret dollar selects blank line")
        let blank = try SearchService.replaceAll(in: text, options: blankOptions)
        try check(blank.count == 1 && blank.text == "😀中" + separator + "blank" + separator + "Ab", "blank line zero-width replacement")
        let captures = SearchOptions(query: "^(ab)$", replacement: "[$1]", regularExpression: true)
        let captured = try SearchService.replaceAll(in: "AB" + separator + "ab", options: captures)
        try check(captured.count == 2 && captured.text == "[AB]" + separator + "[ab]", "anchored case-insensitive capture replacement")
        try check(try SearchService.replacement(in: "AB" + separator + "ab", range: NSRange(location: 2 + (separator as NSString).length, length: 2), options: captures) == "[ab]", "single anchored replacement uses full context")
        var sensitive = captures
        sensitive.caseSensitive = true
        try check(try SearchService.count(in: "AB" + separator + "ab", options: sensitive) == 1, "anchored case-sensitive match")
        let terminal = "a" + separator
        let terminalLength = (terminal as NSString).length
        try check(try SearchService.matches(in: terminal, options: prefixOptions) == [NSRange(location: 0, length: 0)], "ICU caret excludes terminal empty line")
        try check(try SearchService.matches(in: terminal, options: dollarOptions) == [NSRange(location: 1, length: 0), NSRange(location: terminalLength, length: 0)], "ICU dollar matches before terminal separator and at EOF")
        try check(try SearchService.matches(in: terminal, options: blankOptions).isEmpty, "ICU blank anchor excludes terminal empty line")
        try check(try SearchService.count(in: terminal + separator, options: blankOptions) == 1, "ICU blank anchor includes actual trailing blank line")
        let terminalSuffix = try SearchService.replaceAll(in: terminal, options: dollarOptions)
        try check(terminalSuffix.count == 2 && terminalSuffix.text == "a!" + separator + "!", "ICU terminal dollar replacement preserves separator")
    }
    for pattern in ["^", "$", "^$"] {
        let empty = try SearchService.replaceAll(in: "", options: SearchOptions(query: pattern, replacement: "X", regularExpression: true))
        try check(empty.count == 1 && empty.text == "X", "empty document zero-width anchor \(pattern)")
    }
    for pattern in ["(?-m)^", "\\A"] {
        try check(try SearchService.matches(in: "a\nb", options: SearchOptions(query: pattern, regularExpression: true)) == [NSRange(location: 0, length: 0)], "explicit document start \(pattern)")
    }
    for pattern in ["(?-m)$", "\\z"] {
        try check(try SearchService.matches(in: "a\nb", options: SearchOptions(query: pattern, regularExpression: true)) == [NSRange(location: 3, length: 0)], "explicit document end \(pattern)")
    }
    try check(try SearchService.count(in: "a\nb\n", options: SearchOptions(query: "\\z", regularExpression: true)) == 1, "strict document end with terminal newline")
    try check(try SearchService.matches(in: "a\nb", options: SearchOptions(query: "a.b", regularExpression: true)).isEmpty, "dot excludes newline by default")
    try check(try SearchService.count(in: "a\nb", options: SearchOptions(query: "(?s)a.b", regularExpression: true)) == 1, "explicit dotall spans newline")
    let literalAnchors = try SearchService.replaceAll(in: "^$\n^$", options: SearchOptions(query: "^$", replacement: "$1\\"))
    try check(literalAnchors.count == 2 && literalAnchors.text == "$1\\\n$1\\", "literal anchors and replacement remain literal")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("sample.txt")
    try FileService.save("first", to: file, encoding: .utf8)
    try FileService.save("second", to: file, encoding: .utf8)
    try check(try FileService.read(file).text == "second", "atomic overwrite")
    try rejects("failed encode before overwrite") { try FileService.save("中文", to: file, encoding: .latin1) }
    try check(try FileService.read(file).text == "second", "failed save preserves file")
    try rejects("missing file") { _ = try FileService.read(folder.appendingPathComponent("missing")) }
    let snapshot = SessionSnapshot(documents: [DocumentSnapshot(id: UUID(), url: file, text: "draft", savedText: "second", encoding: .utf8, lineEnding: .lf, hasBOM: false, selectionLocation: 2, selectionLength: 1, scrollOffset: 42)], selectedID: nil)
    let service = SessionService(url: folder.appendingPathComponent("session.json"))
    try service.save(snapshot)
    let restored = try service.load()!
    try check(restored.documents[0].text == "draft" && restored.documents[0].savedText == "second", "draft baseline restored")
    try Data("broken".utf8).write(to: service.url)
    try rejects("corrupt session") { _ = try service.load() }
    try service.clear()
    try check(try service.load() == nil, "clear session")
    let sort = TextTools.apply(.sortAscending, to: "b\na\na\n", selection: NSRange(location: 0, length: 6))
    let joinCaret = TextTools.apply(.join, to: "中文 😀\nnext\nlast", selection: NSRange(location: 3, length: 0))
    try check(joinCaret.text == "中文 😀 next\nlast", "join current and next line without selection")
    for separator in ["\n", "\r\n", "\r"] {
        let source = " a\t" + separator + "  中文😀 " + separator + "last"
        let selectedLength = (" a\t" + separator + "  中文😀 " + separator as NSString).length
        let joined = TextTools.apply(.join, to: source, selection: NSRange(location: 1, length: selectedLength - 1))
        try check(joined.text == " a\t   中文😀 " + separator + "last", "join preserves whitespace, ending and next-line boundary \(separator.debugDescription)")
        let caret = TextTools.apply(.join, to: source, selection: NSRange(location: 1, length: 0))
        try check(caret.text == joined.text, "join caret preserves format \(separator.debugDescription)")
        let finalSelection = NSRange(location: (source as NSString).length - 2, length: 0)
        let final = TextTools.apply(.join, to: source, selection: finalSelection)
        try check(final.text == source && final.selection == finalSelection, "join final line preserves text and caret")
        let terminal = "a" + separator
        let terminalCaret = NSRange(location: (terminal as NSString).length, length: 0)
        let terminalResult = TextTools.apply(.join, to: terminal, selection: terminalCaret)
        try check(terminalResult.text == terminal && terminalResult.selection == terminalCaret, "join terminal empty line has no next line")
    }
    try check(TextTools.apply(.join, to: "a\n\nb", selection: NSRange(location: 0, length: 0)).text == "a \nb", "join actual empty next line")
    try check(TextTools.apply(.join, to: "\n\n", selection: NSRange(location: 0, length: 2)).text == " \n", "join selected blank lines")
    try check(TextTools.apply(.join, to: "a\nb", selection: NSRange(location: 0, length: 3)).text == "a b", "join unterminated last selected line")
    try check(TextTools.apply(.join, to: "a\r\nb\rc", selection: NSRange(location: 0, length: 5)).text == "a b\rc", "join keeps final selected line exact ending")
    let oneLineSelection = NSRange(location: 1, length: 2)
    let oneLineJoin = TextTools.apply(.join, to: "one\ntwo", selection: oneLineSelection)
    try check(oneLineJoin.text == "one\ntwo" && oneLineJoin.selection == oneLineSelection, "join single selected line is unchanged")
    let emptyJoin = TextTools.apply(.join, to: "", selection: NSRange(location: 0, length: 0))
    try check(emptyJoin.text.isEmpty && emptyJoin.selection == NSRange(location: 0, length: 0), "join empty document")
    try check(sort.text == "a\na\nb\n", "line sorting preserves trailing newline")
    try check(TextTools.apply(.removeDuplicates, to: "a\na\nb\n", selection: NSRange(location: 0, length: 6)).text == "a\nb\n", "deduplicate lines")
    try check(TextTools.rectangle(in: "a\n中文x\n\tz", lines: 0...2, columns: 2..<4, replacement: "!", tabWidth: 4) == "a !\n中!x\n  !z", "rectangle display columns")
    try check(TextTools.apply(.duplicate, to: "a\nb", selection: NSRange(location: 0, length: 0)).text == "a\na\nb", "duplicate current line")
    try check(TextTools.apply(.delete, to: "a\nb", selection: NSRange(location: 0, length: 0)).text == "b", "delete current line")
    try check(TextTools.apply(.moveDown, to: "a\nb", selection: NSRange(location: 0, length: 0)).text == "b\na", "move into final line")
    try check(TextTools.apply(.moveUp, to: "a\nb", selection: NSRange(location: 2, length: 0)).text == "b\na", "move final line up")
    try check(TextTools.apply(.trimTrailing, to: "a \r\nb\t\r\n", selection: NSRange(location: 0, length: 8)).text == "a\r\nb\r\n", "trim CRLF")
    try check(TextTools.apply(.removeBlank, to: "a\n  \nb", selection: NSRange(location: 0, length: 6)).text == "a\nb", "remove blank")
    try check(TextTools.apply(.indent, to: "a\nb", selection: NSRange(location: 0, length: 2)).text == "    a\nb", "selection end excludes next line")
    try check(TextTools.apply(.unindent, to: "  a\n\tb", selection: NSRange(location: 0, length: 6)).text == "a\nb", "unindent tabs and short spaces")
    try check(TextTools.rectangle(in: "😀x", lines: 0...0, columns: 0..<2, replacement: "A") == "Ax", "rectangle emoji grapheme")
    let hundred = Array(repeating: "abcd", count: 100).joined(separator: "\n")
    try check(TextTools.rectangle(in: hundred, lines: 0...99, columns: 1..<3, replacement: "X").split(separator: "\n").allSatisfy { $0 == "aXd" }, "100 line rectangle")
    try check(try TextTools.formatJSON("{\"x\":1}", pretty: false) == "{\"x\":1}", "JSON tool")
    print("Core assertions passed (\(checks) checks)")
}
