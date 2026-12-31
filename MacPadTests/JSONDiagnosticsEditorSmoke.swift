import AppKit

private final class JSONDiagnosticsWeakBox<T: AnyObject> {
    weak var value: T?
    init(_ value: T?) { self.value = value }
}
@main struct JSONDiagnosticsEditorSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        guard MacPadEnvironment.testRoot != nil else { fatalError("Use isolated MACPAD_TEST_ROOT") }
        func wait(_ seconds: Double = 0.7) {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        }
        let original = "{\"na\nme\":1}"
        let document = EditorDocument(text: original, savedText: original)
        document.language = "JSON"
        let surface = EditorSurface(document: document, settings: EditorSettings())
        document.surface = surface
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = surface.scrollView
        surface.select(NSRange(location: 2, length: 0))
        let selection = surface.textView.selectedRange()
        let layout = surface.textView.layoutManager!
        layout.ensureLayout(for: surface.textView.textContainer!)
        let glyph = layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 3), in: surface.textView.textContainer!)
        let scroll = surface.scrollView.contentView.bounds.origin
        let undo = surface.textView.undoManager!
        undo.removeAllActions()
        wait()
        guard case .result(.invalid(let d)) = document.jsonDiagnosticState else { fatalError("native JSON diagnostic must appear") }
        precondition(d.reason == .unescapedControl)
        precondition(layout.temporaryAttribute(.spellingState, atCharacterIndex: 1, effectiveRange: nil) as? Int == 1)
        precondition(surface.textView.textStorage?.attribute(.spellingState, at: 1, effectiveRange: nil) == nil)
        precondition(document.text == original && !document.isDirty && surface.textView.selectedRange() == selection)
        precondition(!undo.canUndo && surface.scrollView.contentView.bounds.origin == scroll)
        precondition(layout.boundingRect(forGlyphRange: NSRange(location: 0, length: 3), in: surface.textView.textContainer!) == glyph)

        document.language = "Plain Text"
        precondition(document.jsonDiagnosticState == .inactive)
        precondition(layout.temporaryAttribute(.spellingState, atCharacterIndex: 1, effectiveRange: nil) == nil)
        wait()
        precondition(document.jsonDiagnosticState == .inactive, "stale JSON result cannot install")
        document.language = "JSON"
        wait()
        // Composition hides an existing mark even when its first marked replacement is empty.
        surface.textView.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: 2, length: 0))
        precondition(layout.temporaryAttribute(.spellingState, atCharacterIndex: 1, effectiveRange: nil) == nil)
        surface.textView.unmarkText()
        surface.compositionDidEnd()
        wait()
        precondition(document.jsonDiagnosticState != .inactive)
        surface.textView.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 2, length: 0))
        wait()
        precondition(document.jsonDiagnosticState == .checking, "IME must not parse or show diagnostics during composition")
        surface.textView.insertText("n", replacementRange: NSRange(location: NSNotFound, length: 0))
        wait()
        guard case .result(.invalid) = document.jsonDiagnosticState else { fatalError("committed IME must resume diagnostics") }

        precondition(surface.replace(NSRange(location: 0, length: surface.textView.string.utf16.count), with: "{}"))
        precondition(document.jsonDiagnosticState == .checking)
        precondition(layout.temporaryAttribute(.spellingState, atCharacterIndex: 0, effectiveRange: nil) == nil)
        wait()
        precondition(document.jsonDiagnosticState == .result(.valid))
        undo.undo()
        wait()
        guard case .result(.invalid) = document.jsonDiagnosticState else { fatalError("undo must revalidate") }
        // Latest-only coalescing, including a long request superseded while running.
        document.text = "[" + String(repeating: "0,", count: 1000000) + "0]"
        wait(0.26)
        for text in ["{", "[]", "[", "true"] {
            document.text = text
        }
        wait()
        precondition(document.jsonDiagnosticState == .result(.valid))
        document.isLargeFile = true
        precondition(document.jsonDiagnosticState == .result(.skipped(.largeFile)))
        document.isLargeFile = false
        _ = surface.replace(NSRange(location: 0, length: surface.textView.string.utf16.count), with: "[1")
        wait()
        document.canEdit = { false }
        surface.textView.isEditable = false
        surface.jumpToJSONDiagnostic()
        precondition(surface.textView.selectedRange() == NSRange(location: 2, length: 0), "EOF jump preserves real zero range even when locked")
        precondition(layout.temporaryAttribute(.spellingState, atCharacterIndex: 1, effectiveRange: nil) as? Int == 1)
        // Programmatic model edits also schedule validation, independently of selection/theme/scroll.
        document.text = "null"
        wait()
        precondition(document.jsonDiagnosticState == .result(.valid))
        document.language = "Plain Text"
        document.language = "JSON"
        document.language = "Plain Text"
        wait()
        precondition(document.jsonDiagnosticState == .inactive)
        // Drain native AppKit autoreleases before checking ownership; the worker remains
        // cancellable and must not own either object after this scope exits.
        let released = autoreleasepool { () -> (JSONDiagnosticsWeakBox<EditorSurface>, JSONDiagnosticsWeakBox<EditorDocument>) in
            var closingDocument: EditorDocument? = EditorDocument(text: "{}")
            var closingSurface: EditorSurface? = EditorSurface(document: closingDocument!, settings: EditorSettings())
            closingDocument!.surface = closingSurface
            wait(0.4) // Settle native initialization/highlighting before starting a JSON-only request.
            closingDocument!.language = "JSON"
            closingDocument!.text = String(repeating: " ", count: 4000000)
            wait(0.26)
            let surfaceBox = JSONDiagnosticsWeakBox(closingSurface)
            let documentBox = JSONDiagnosticsWeakBox(closingDocument)
            closingDocument!.surface = nil
            closingSurface = nil
            closingDocument = nil
            return (surfaceBox, documentBox)
        }
        precondition(released.0.value == nil && released.1.value == nil, "background diagnostics cannot retain a closed editor or document")
        wait(0.1)
        window.orderOut(nil)
        print("JSON diagnostics editor smoke passed")
    }
}
