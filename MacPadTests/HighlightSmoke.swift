import AppKit

@MainActor private final class CompositionTextView: NSTextView {
    var composing = false
    override func hasMarkedText() -> Bool { composing || super.hasMarkedText() }
}

@main struct HighlightSmoke {
    @MainActor static func main() {
        let parser = SyntaxParser()
        func roles(_ source: String, _ language: String, _ needle: String) -> Set<SyntaxRole> {
            let tokens = parser.tokens(source: source, language: language)
            precondition(parser.lastError == nil, parser.lastError ?? "")
            let range = (source as NSString).range(of: needle)
            precondition(range.location != NSNotFound)
            return Set(tokens.filter { NSIntersectionRange($0.range, range).length > 0 }.map(\.role))
        }
        func expect(_ source: String, _ language: String, _ needle: String, _ role: SyntaxRole) {
            let actual = roles(source, language, needle)
            precondition(actual.contains(role), "\(language) \(needle) expected \(role), got \(actual)")
        }
        func expectEffective(_ source: String, _ language: String, _ needle: String, _ role: SyntaxRole) {
            let range = (source as NSString).range(of: needle)
            let token = parser.tokens(source: source, language: language).last { NSLocationInRange(range.location, $0.range) }
            precondition(token?.role == role, "\(language) final role for \(needle) expected \(role), got \(String(describing: token?.role))")
        }
        expectEffective("const x = `hello ${name}`;", "JavaScript", "name", .variable)
        expectEffective("*hello `code`*", "Markdown", "code", .string)
        expectEffective("function f(require) { return require; }", "JavaScript", "require;", .variable)
        expectEffective("> *hello\n> world*\n", "Markdown", "world", .emphasis)
        expectEffective("- *hello\n  world*\n", "Markdown", "world", .emphasis)
        expectEffective("@org.example.Mark class A {}", "Java", "example", .annotation)
        expectEffective("@Mark(value = \"hello\") class A {}", "Java", "hello", .string)
        let java = "@Override public class Demo { private String name; public Demo() {} public String greet() { return this.name; } }"
        expect(java, "Java", "Override", .annotation)
        expect(java, "Java", "public", .keyword)
        expect(java, "Java", "String", .type)
        expect(java, "Java", "name", .property)
        expect(java, "Java", "greet", .function)
        expect("class Demo { Demo() {} }", "Java", "Demo()", .constructor)
        let json = "{\"key\": \"value\", \"count\": 42, \"ok\": true, \"empty\": null}"
        expect(json, "JSON", "key", .jsonKey)
        expect(json, "JSON", "value", .string)
        precondition(!roles(json, "JSON", "value").contains(.property))
        expect(json, "JSON", "42", .number)
        expect(json, "JSON", "true", .literal)
        expect(json, "JSON", "null", .literal)
        let cases: [(String, String, String, SyntaxRole)] = [
            ("JavaScript", "const greet = () => `hello ${name}`;", "const", .keyword),
            ("TypeScript", "interface Demo { name: string }", "string", .type),
            ("Python", "def greet():\n return 42", "greet", .function),
            ("SQL", "SELECT name FROM users WHERE id = 42;", "SELECT", .keyword),
            ("XML", "<!-- comment -->\n<hello value=\"42\"/>", "comment", .comment),
            ("HTML", "<html><body>hello</body></html>", "html", .tag),
            ("CSS", "body { color: red; width: 42px; }", "color", .cssProperty),
            ("YAML", "hello: true\nbody: |\n  multiline\n  text\nnext: 42", "multiline", .string),
            ("Markdown", "# Heading\n\n**bold** and [link](https://example.com)\n", "Heading", .heading),
            ("Markdown", "**bold** and [link](https://example.com)\n", "bold", .emphasis),
            ("Markdown", "[link](https://example.com)\n", "https://example.com", .link),
            ("Shell", "if true; then\n echo \"hello\"\nfi", "if", .keyword),
            ("Properties", "# comment\nhello = world", "hello", .property),
            ("Go", "package main\nfunc main() { println(`hello`) }", "main()", .function),
            ("Swift", "import Foundation\nlet value = 42", "let", .keyword)
        ]
        for (language, source, needle, role) in cases { expect(source, language, needle, role) }
        expect("/* first\nstill comment\n*/ public class A {}", "Java", "still", .comment)
        precondition(!roles("// first\nstill comment\n*/ public class A {}", "Java", "still").contains(.comment))
        expect("/* outer\n/* inner */\nstill comment\n*/ let value = 42", "Swift", "still", .comment)
        for language in ["Java", "Python", "Swift"] {
            let source = language == "Java" ? "class A { String x = \"\"\"\nhello\nworld\n\"\"\"; }" : "\"\"\"\nhello\nworld\n\"\"\""
            expect(source, language, "world", .string)
        }
        expect("let emoji = \"👩🏽‍💻中文\"\nlet value = 42", "Swift", "42", .number)
        // Compare a reused incremental tree against a fresh parse after Unicode edits.
        let edits = ["{\"👩🏽‍💻\": 1}", "{\"👩🏽‍💻中文\": 42}", "{\"x\": null}", "", "{\"again\": true}"]
        for source in edits {
            precondition(parser.tokens(source: source, language: "JSON") == SyntaxParser().tokens(source: source, language: "JSON"))
        }

        let view = CompositionTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.allowsUndo = true
        let engine = SyntaxHighlightEngine()
        func color(_ needle: String) -> NSColor? {
            let range = (view.string as NSString).range(of: needle)
            return view.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: range.location, effectiveRange: nil) as? NSColor
        }
        func waitFor(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(20)
            while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(condition(), "Background highlighter timed out")
        }
        view.string = "{\"key\": \"👩🏽‍💻中文\", \"count\": 42}"
        view.setSelectedRange(NSRange(location: 2, length: 3))
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textStorage!.fixAttributes(in: NSRange(location: 0, length: view.textStorage!.length))
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        let before = view.textStorage!.copy() as! NSAttributedString
        let undoBefore = view.undoManager?.canUndo
        engine.highlight(view, language: "JSON")
        waitFor { color("42") != nil }
        precondition(color("key") != color("👩🏽‍💻中文"))
        precondition(view.textStorage!.isEqual(to: before))
        precondition(view.selectedRange() == NSRange(location: 2, length: 3))
        precondition(view.undoManager?.canUndo == undoBefore)
        view.appearance = NSAppearance(named: .darkAqua)
        engine.highlight(view, language: "JSON")
        precondition(color("key") == SyntaxTheme.color(for: .jsonKey, appearance: view.effectiveAppearance))
        view.appearance = NSAppearance(named: .aqua)
        engine.highlight(view, language: "JSON")
        precondition(color("key") == SyntaxTheme.color(for: .jsonKey, appearance: view.effectiveAppearance))
        // Canonically equivalent Unicode edits still change TextKit offsets.
        view.string = "class A { String s = \"é\"; int x = 1; }"
        engine.highlight(view, language: "Java")
        waitFor { color("1") != nil }
        view.string = "class A { String s = \"e\u{301}\"; int x = 1; }"
        engine.highlight(view, language: "Java")
        waitFor { color("1") == SyntaxTheme.color(for: .number, appearance: view.effectiveAppearance) }
        // A completed parse deferred during composition must retry afterward.
        view.string = "{\"composing\": \"value\"}"
        engine.highlight(view, language: "JSON")
        view.composing = true
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        precondition(color("composing") == nil)
        view.composing = false
        engine.highlight(view, language: "JSON")
        waitFor { color("composing") != nil }
        // A pending result from a previous document/language cannot repaint plain text.
        view.string = String(repeating: "class A { String x; }\n", count: 2000)
        engine.highlight(view, language: "Java")
        view.string = "plain 42"
        engine.highlight(view, language: "Plain Text")
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        precondition(color("42") == nil)
        view.string = String(repeating: "a", count: 2 * 1024 * 1024 + 1)
        engine.highlight(view, language: "Swift")
        precondition(view.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil)
        print("PASS native syntax roles for 15 languages, Markdown inline, incremental Unicode, async generation, themes, storage, selection, undo and 2 MiB limit")
    }
}
