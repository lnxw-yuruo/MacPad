import Foundation

@main struct CompactJoinSmoke {
    static func main() {
        guard let operation = LineOperation(rawValue: "compactJoin") else {
            fatalError("compactJoin operation must be available independently of join")
        }
        let result = TextTools.apply(operation, to: "a \n b", selection: NSRange(location: 0, length: 0))
        precondition(result.text == "ab", "compact join removes actual whitespace")
        func check(_ input: String, _ expected: String, _ selection: NSRange = NSRange(location: 0, length: 0),
                   caret: NSRange? = nil) {
            let output = TextTools.apply(operation, to: input, selection: selection)
            precondition(output.text.utf8.elementsEqual(expected.utf8), "literal output differs: \(input.debugDescription)")
            if let caret { precondition(output.selection == caret, "incorrect resulting selection for \(input.debugDescription)") }
        }
        // Independent Unicode White_Space fixture, not generated from the implementation predicate.
        let whitespace: [UInt32] = [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0x85, 0xA0, 0x1680,
            0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200A,
            0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
        for code in whitespace + [0x200B, 0xFEFF] {
            let separator = String(Unicode.Scalar(code)!)
            check("a" + separator + "b", "ab")
        }
        let brokenJSON = " { \n\"na\nme\" : \"a b\\n\\t\\u0020\\\"\\\\\", \"items\" : [ 1, true, null ] } \r\n"
        check(brokenJSON, #"{"name":"ab\n\t\u0020\"\\","items":[1,true,null]}"#)
        let kept = "中文日本語👩🏽‍💻👨‍👩‍👧‍👦e\u{301}\u{200C}\u{FE0F}\u{2060}\u{180E}\u{0000}\u{001C}"
        check(" \n" + kept + "\t", kept)
        check("", "", caret: NSRange(location: 0, length: 0))
        check(" \t\r\n\u{200B}\u{FEFF}", "", caret: NSRange(location: 0, length: 0))
        check("single line", "singleline")
        check("unchanged", "unchanged", NSRange(location: 4, length: 0), caret: NSRange(location: 4, length: 0))
        check(" L \na b\r\n R ", " L \nab\r\n R ", NSRange(location: 4, length: 3), caret: NSRange(location: 4, length: 2))
        check("a \t b", "ab", NSRange(location: 1, length: 3), caret: NSRange(location: 1, length: 0))
        check("a\r\nb", "a\nb", NSRange(location: 1, length: 1), caret: NSRange(location: 1, length: 0))
        check("a\r\nb", "a\rb", NSRange(location: 2, length: 1))
        // Selecting the space before a combining mark must not swallow the neighboring scalar.
        check("a \u{301} z", "a\u{301} z", NSRange(location: 1, length: 1))
        check("😀 \t中 x", "😀中x", NSRange(location: 5, length: 0), caret: NSRange(location: 3, length: 0))
        check("a 😀 b", "a😀b", NSRange(location: 3, length: 0), caret: NSRange(location: 1, length: 0))
        let surrogateEdit = TextTools.compactJoinEdit(in: "x😀 y", selection: NSRange(location: 2, length: 2))
        precondition(surrogateEdit.range == NSRange(location: 1, length: 3))
        precondition(surrogateEdit.replacement == "😀" && surrogateEdit.selection == NSRange(location: 1, length: 2))
        let surrogateEnd = TextTools.compactJoinEdit(in: "x 😀y", selection: NSRange(location: 1, length: 2))
        precondition(surrogateEnd.range == NSRange(location: 1, length: 3) && surrogateEnd.replacement == "😀")
        check("a b", "ab", NSRange(location: -10, length: Int.max), caret: NSRange(location: 0, length: 2))
        check("a b", "a b", NSRange(location: NSNotFound, length: Int.max), caret: NSRange(location: 3, length: 0))
        check("a b", "ab", NSRange(location: Int.max, length: -1), caret: NSRange(location: 2, length: 0))
        let precise = TextTools.compactJoinEdit(in: "untouched\na b\nuntouched", selection: NSRange(location: 10, length: 3))
        precondition(precise.range == NSRange(location: 10, length: 3) && precise.replacement == "ab")
        precondition(TextTools.apply(.join, to: "a\nb", selection: NSRange(location: 0, length: 0)).text == "a b",
                     "normal join continues to insert a space")
        for size in [4, 8] {
            let unit = "{ \"名\" : \"中 文😀\\n\", \"x\" : [ 1, 2 ] }\r\n"
            let cleaned = #"{"名":"中文😀\n","x":[1,2]}"#
            let count = size * 1024 * 1024 / unit.utf8.count
            let input = String(repeating: unit, count: count)
            let expected = String(repeating: cleaned, count: count)
            let start = Date()
            let edit = TextTools.compactJoinEdit(in: input, selection: NSRange(location: input.utf16.count, length: 0))
            let elapsed = Date().timeIntervalSince(start)
            precondition(edit.replacement.utf8.elementsEqual(expected.utf8))
            precondition(edit.selection == NSRange(location: expected.utf16.count, length: 0))
            print(String(format: "Compact join %d MiB synthetic input: %.3f s", size, elapsed))
        }
        print("PASS compact join: literal scalars, exact ranges, caret mapping, malformed bounds, normal join, 4/8 MiB")
    }
}
