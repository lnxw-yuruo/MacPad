import AppKit
import SwiftUI

@main struct SaveLayoutSmoke {
    @MainActor static func settle(_ host: NSView) async throws {
        for _ in 0..<25 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 8_000_000)
        }
    }

    @MainActor static func firstView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let found = view as? T { return found }
        return view.subviews.lazy.compactMap { firstView(type, in: $0) }.first
    }

    @MainActor static func main() async throws {
        _ = NSApplication.shared
        setbuf(stdout, nil)
        let root = MacPadEnvironment.testRoot!
        let folder = root.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("indented.json")
        let lines = (0..<4_800).map { "\t    \"key\($0)\": \"" + String(repeating: "value", count: 30) + "\"," }
        let original = "{\n" + lines.joined(separator: "\n") + "\n}"
        try Data(original.utf8).write(to: file)
        let state = AppState()
        state.settings.wrap = false
        state.message = ""
        state.workspace.open(folder)
        await state.workspace.waitForLoads()
        state.open(file)
        for _ in 0..<200 where state.active?.url != file { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(state.active?.url == file)
        state.message = ""
        let document = state.active!
        let host = NSHostingView(rootView: MainWindowView(state: state, settings: state.settings))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1_100, height: 750),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        try await settle(host)
        let split = firstView(NSSplitView.self, in: host)!
        let outline = firstView(NSOutlineView.self, in: host)!
        let surface = state.surface(for: document)
        let view = surface.textView
        for (size, toolbar, wrap) in [(NSSize(width: 1_100, height: 750), true, false),
                                      (NSSize(width: 700, height: 450), false, true),
                                      (NSSize(width: 1_800, height: 1_000), true, false)] {
            state.settings.toolbar = toolbar
            state.settings.wrap = wrap
            window.setContentSize(size)
            try await settle(host)
            split.setPosition(289, ofDividerAt: 0)
            try await settle(host)
            window.makeFirstResponder(view)
            view.setSelectedRange(NSRange(location: view.string.utf16.count - 1, length: 0))
            view.insertText("\n\t    \"newKey\": true\n", replacementRange: view.selectedRange())
            try await settle(host)
            view.scrollRangeToVisible(view.selectedRange())
            let clip = surface.scrollView.contentView
            clip.scroll(to: NSPoint(x: wrap ? 0 : 70, y: clip.bounds.minY))
            surface.scrollView.reflectScrolledClipView(clip)
            try await settle(host)
            let expectedText = view.string
            let expectedSelection = view.selectedRange()
            let expectedParagraph = view.typingAttributes[.paragraphStyle] as! NSParagraphStyle
            let token = (view.string as NSString).range(of: "\"newKey\"", options: .backwards)
            let expectedStoredParagraph = view.textStorage!.attribute(.paragraphStyle, at: token.location, effectiveRange: nil) as! NSParagraphStyle
            func tokenFrame() -> NSRect {
                let manager = view.layoutManager!
                let glyphs = manager.glyphRange(forCharacterRange: token, actualCharacterRange: nil)
                let rect = manager.boundingRect(forGlyphRange: glyphs, in: view.textContainer!)
                    .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
                return view.convert(rect, to: host)
            }
            let expectedGlyph = tokenFrame()
            let beforeTree = outline.enclosingScrollView!.convert(outline.enclosingScrollView!.bounds, to: host)
            let beforeEditor = surface.scrollView.convert(surface.scrollView.bounds, to: host)
            let beforeViewport = clip.bounds
            precondition(abs(beforeTree.width - 289) < 2, "user must be able to resize the sidebar")
            state.savePreparationHook = { usleep(600_000) }
            state.saveCommitHook = { usleep(600_000) }
            let save = Task { await state.save(document) }
            try await Task.sleep(nanoseconds: 40_000_000)
            precondition(state.savingDocumentIDs.contains(document.id))
            try await settle(host)
            func verify(_ phase: String) {
                let tree = outline.enclosingScrollView!.convert(outline.enclosingScrollView!.bounds, to: host)
                let editor = surface.scrollView.convert(surface.scrollView.bounds, to: host)
                let paragraph = view.typingAttributes[.paragraphStyle] as! NSParagraphStyle
                let stored = view.textStorage!.attribute(.paragraphStyle, at: token.location, effectiveRange: nil) as! NSParagraphStyle
                let glyph = tokenFrame()
                print("save geometry \(phase) size=\(size) toolbar=\(toolbar) wrap=\(wrap) tree=\(tree) editor=\(editor) viewport=\(clip.bounds)")
                precondition(firstView(NSSplitView.self, in: host) === split && firstView(NSOutlineView.self, in: host) === outline,
                             "save must retain native split and tree identity")
                precondition(abs(tree.width - beforeTree.width) < 1, "save must preserve the manually resized sidebar")
                precondition(editor == beforeEditor, "save must preserve the editor frame in both dimensions")
                precondition(clip.bounds == beforeViewport, "save must preserve the scrolled viewport")
                precondition(document.text.utf8.elementsEqual(expectedText.utf8) && view.string.utf8.elementsEqual(expectedText.utf8) && view.selectedRange() == expectedSelection,
                             "save must preserve source indentation and selection")
                precondition(paragraph.isEqual(expectedParagraph) && stored.isEqual(expectedStoredParagraph),
                             "save must preserve both stored and typing paragraph tab stops")
                precondition(abs(glyph.minX - expectedGlyph.minX) < 1 && abs(glyph.minY - expectedGlyph.minY) < 1,
                             "save must preserve the visible indented token glyph position")
            }
            verify("preparing")
            try await Task.sleep(nanoseconds: 450_000_000)
            precondition(state.savingDocumentIDs.contains(document.id))
            try await settle(host)
            verify("committing")
            let saved = await save.value
            precondition(saved)
            try await settle(host)
            verify("after")
            let savedData = try Data(contentsOf: file)
            precondition(savedData == Data(expectedText.utf8))
        }
        print("PASS save preserves user sidebar width, editor frame, scrolled long-document viewport, tabs, text and selection")
    }
}
