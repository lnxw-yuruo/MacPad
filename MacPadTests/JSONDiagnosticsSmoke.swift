import Foundation
@main struct JSONDiagnosticsSmoke {
    static func main() {
        let result = JSONSyntaxValidator.validate("{\"na\nme\":1}")
        guard case .invalid(let diagnostic) = result else { fatalError("cross-line key must be invalid") }
        precondition(diagnostic.reason == .unescapedControl && diagnostic.line == 1 && diagnostic.column == 5)

        let valid = ["null", "true", "false", "0", "-0.1e+99999", "1" + String(repeating: "0", count: 10000),
                     #"{"key space":"literal x text \\x41", "中文😀":[true,null,1]}"#,
                     #""\"\\\/\b\f\n\r\t\u0041\uD800""#, " [ ] \r\n", "{}"]
        for text in valid { precondition(JSONSyntaxValidator.validate(text) == .valid, "valid JSON rejected: \(text.prefix(80))") }
        let invalid = ["", " ", "{", "[", "[1,]", "{\"a\":1,}", "{\"a\" 1}", "{a:1}", "[1 2]", "{}{}", "// hi", "/*hi*/0",
                       "01", "-", "1.", "1e", "1e+", "+1", "NaN", "undefined", "tru", #""\x41""#, #""\u123z""#, #""\u12""#, "\"open"]
        for text in invalid {
            guard case .invalid = JSONSyntaxValidator.validate(text) else { fatalError("invalid JSON accepted: \(text)") }
        }
        for scalar in 0..<32 {
            let text = "\"a" + String(UnicodeScalar(scalar)!) + "b\""
            guard case .invalid(let d) = JSONSyntaxValidator.validate(text) else { fatalError("raw control accepted") }
            precondition(d.reason == .unescapedControl && d.range.location == 2 && d.displayRange == NSRange(location: 0, length: 2))
        }
        guard case .invalid(let unicode) = JSONSyntaxValidator.validate("{\"😀e\u{301}\":0,\r\n\"a\":\\x}") else { fatalError() }
        precondition(unicode.line == 2 && unicode.column == 5 && unicode.range.location == 16)
        guard case .invalid(let eof) = JSONSyntaxValidator.validate("[😀") else { fatalError() }
        precondition(eof.range == NSRange(location: 1, length: 2))
        guard case .invalid(let end) = JSONSyntaxValidator.validate("[1") else { fatalError() }
        precondition(end.range == NSRange(location: 2, length: 0) && end.column == 3)
        for separator in ["\r", "\n", "\r\n"] {
            guard case .invalid(let d) = JSONSyntaxValidator.validate(separator + "?") else { fatalError() }
            precondition(d.line == 2 && d.column == 1)
        }
        guard case .invalid(let grapheme) = JSONSyntaxValidator.validate("\"👩🏽‍💻e\u{301}\" ?") else { fatalError() }
        precondition(grapheme.column == 6)
        precondition(JSONSyntaxValidator.validate("[]", maxBytes: 1) == .skipped(.size))
        precondition(JSONSyntaxValidator.validate("[[0]]", maxDepth: 1) == .skipped(.depth))
        precondition(JSONSyntaxValidator.validate("0", timeBudget: -1) == .skipped(.time))
        precondition(JSONSyntaxValidator.validate("0", cancelled: { true }) == .cancelled)
        precondition(JSONSyntaxValidator.validate(String(repeating: "[", count: 513)) == .skipped(.depth))
        precondition(JSONSyntaxValidator.validate(String(repeating: " ", count: 8 * 1024 * 1024 + 1)) == .skipped(.size))
        var calls = 0
        precondition(JSONSyntaxValidator.validate(String(repeating: " ", count: 10000), cancelled: { calls += 1; return calls > 3 }) == .cancelled)
        guard case .invalid(let insideGrapheme) = JSONSyntaxValidator.validate("1\u{301}") else { fatalError() }
        precondition(insideGrapheme.column == 1, "an error inside a visible grapheme uses that grapheme's column")
        let emojiSource = " " + String(repeating: "😀", count: 10000)
        calls = 0
        precondition(JSONSyntaxValidator.validate(emojiSource, cancelled: { calls += 1; return calls > 3 }) == .cancelled,
                     "conversion checkpoints must not miss odd UTF16 prefixes")
        let escapedSource = "\"" + String(repeating: #"\u0041"#, count: 20000) + "\""
        calls = 0
        let conversionChecks = escapedSource.unicodeScalars.count / 1024
        precondition(JSONSyntaxValidator.validate(escapedSource, cancelled: { calls += 1; return calls > conversionChecks + 4 }) == .cancelled,
                     "escape scanner checkpoints must not depend on exact source offsets")
        guard case .invalid(let visibleEnd) = JSONSyntaxValidator.validate("[1 \r\n") else { fatalError() }
        precondition(visibleEnd.range == NSRange(location: 5, length: 0) && visibleEnd.displayRange == NSRange(location: 1, length: 1))
        // An independent parser agrees over their shared grammar, including top-level fragments.
        for text in valid.filter({ $0.utf16.count < 500 && !$0.contains("D800") && !$0.contains("99999") }) + invalid.filter({ !$0.contains(",]") && !$0.contains(",}") }) {
            let foundationAccepts = (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) != nil
            precondition((JSONSyntaxValidator.validate(text) == .valid) == foundationAccepts, "parser disagreement: \(text)")
        }
        print("JSON diagnostics smoke passed")
    }
}
