import AppKit

@MainActor private final class ViewportTextView: NSTextView {
    var viewport = NSRect(x: 0, y: 0, width: 800, height: 400)
    override var visibleRect: NSRect { viewport }
}

@main struct HighlightScrollSmoke {
    @MainActor static func main() {
        let view = ViewportTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 200000))
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.string = "[\n" + (0..<5000).map { "{\"key\($0)\": \"value\($0)\", \"count\": \($0)},\n" }.joined() + "]"
        let engine = SyntaxHighlightEngine()
        let layout = view.layoutManager!
        layout.ensureLayout(for: view.textContainer!)
        func color(_ needle: String) -> NSColor? {
            let range = (view.string as NSString).range(of: needle)
            return layout.temporaryAttribute(.foregroundColor, atCharacterIndex: range.location, effectiveRange: nil) as? NSColor
        }
        engine.highlight(view, language: "JSON")
        let deadline = Date().addingTimeInterval(30)
        while color("key0") == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(color("key0") != nil, "initial parse timed out")
        let target = (view.string as NSString).range(of: "key4000")
        let glyphs = layout.glyphRange(forCharacterRange: target, actualCharacterRange: nil)
        let rect = layout.boundingRect(forGlyphRange: glyphs, in: view.textContainer!)
        view.viewport.origin.y = rect.minY + view.textContainerOrigin.y
        // This is the scroll callback: no run loop, debounce, or background wait is allowed.
        engine.viewportDidChange(view)
        precondition(color("key4000") == SyntaxTheme.color(for: .jsonKey, appearance: view.effectiveAppearance), "new viewport must have color immediately on scroll")
        precondition(color("key0") != nil, "scroll must preserve foreground attributes outside the viewport")
        var maximum = 0.0
        for line in stride(from: 500, through: 4500, by: 100) {
            let range = (view.string as NSString).range(of: "key\(line)")
            let glyph = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            view.viewport.origin.y = layout.boundingRect(forGlyphRange: glyph, in: view.textContainer!).minY + view.textContainerOrigin.y
            let start = CFAbsoluteTimeGetCurrent()
            engine.viewportDidChange(view)
            maximum = max(maximum, (CFAbsoluteTimeGetCurrent() - start) * 1000)
            precondition(color("key\(line)") == SyntaxTheme.color(for: .jsonKey, appearance: view.effectiveAppearance))
        }
        precondition(maximum < 32, "viewport paint exceeded 32 ms: \(maximum)")
        // Four times as many tokens must still paint only the viewport's intervals.
        view.viewport.origin.y = 0
        view.string = "[\n" + (0..<20000).map { "{\"key\($0)\": \"value\($0)\", \"count\": \($0)},\n" }.joined() + "]"
        layout.ensureLayout(for: view.textContainer!)
        engine.highlight(view, language: "JSON")
        let largeDeadline = Date().addingTimeInterval(30)
        while color("key0") == nil && Date() < largeDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(color("key0") != nil)
        var largeMaximum = 0.0
        for line in stride(from: 1000, through: 19000, by: 1000) {
            let range = (view.string as NSString).range(of: "key\(line)")
            let glyph = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            view.viewport.origin.y = layout.boundingRect(forGlyphRange: glyph, in: view.textContainer!).minY + view.textContainerOrigin.y
            let start = CFAbsoluteTimeGetCurrent()
            engine.viewportDidChange(view)
            largeMaximum = max(largeMaximum, (CFAbsoluteTimeGetCurrent() - start) * 1000)
            precondition(color("key\(line)") == SyntaxTheme.color(for: .jsonKey, appearance: view.effectiveAppearance))
        }
        precondition(largeMaximum < 32, "20000-line viewport exceeded 32 ms: \(largeMaximum)")
        precondition(largeMaximum < max(16, maximum * 3), "viewport paint should not scale with total document tokens")
        print("PASS 20000-line JSON scaling; max viewport paint \(String(format: "%.2f", largeMaximum)) ms")

        // An enclosing template string must not override its nested variable capture.
        view.viewport.origin.y = 0
        view.string = (0..<5000).map { "const value\($0) = `hello ${name\($0)}`;\n" }.joined()
        layout.ensureLayout(for: view.textContainer!)
        engine.highlight(view, language: "JavaScript")
        let nestedDeadline = Date().addingTimeInterval(30)
        while color("name0") == nil && Date() < nestedDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let nested = (view.string as NSString).range(of: "name4000")
        let nestedGlyph = layout.glyphRange(forCharacterRange: nested, actualCharacterRange: nil)
        view.viewport.origin.y = layout.boundingRect(forGlyphRange: nestedGlyph, in: view.textContainer!).minY + view.textContainerOrigin.y
        engine.viewportDidChange(view)
        precondition(color("name4000") == SyntaxTheme.color(for: .variable, appearance: view.effectiveAppearance), "interval query must preserve nested capture priority")

        // A source edit invalidates cached offsets synchronously, including direct storage edits.
        view.textStorage!.replaceCharacters(in: NSRange(location: 0, length: view.textStorage!.length), with: "plain 42")
        view.viewport.origin.y = 0
        engine.viewportDidChange(view)
        precondition(color("42") == nil, "scroll must reject tokens from an earlier revision")
        engine.highlight(view, language: "Plain Text")
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        precondition(color("42") == nil)
        print("PASS 5000-line JSON immediate scroll color and retained attributes; max viewport paint \(String(format: "%.2f", maximum)) ms")
    }
}
