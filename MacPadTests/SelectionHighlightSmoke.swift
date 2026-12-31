import AppKit

@MainActor private final class CountingSelectionLayout: NSLayoutManager {
    var backgroundClears = 0
    override func removeTemporaryAttribute(_ name: NSAttributedString.Key, forCharacterRange range: NSRange) {
        if name == .backgroundColor { backgroundClears += 1 }
        super.removeTemporaryAttribute(name, forCharacterRange: range)
    }
}

@main struct SelectionHighlightSmoke {
    @MainActor static func main() {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.allowsUndo = true
        let engine = SelectionHighlightEngine()
        view.regionPalette = RegionPalette(theme: RegionTheme(mode: "light", backgroundHex: "#FFFFFF"), region: .editor, fallback: NSAppearance(named: .aqua)!)
        let storage = NSTextStorage(string: String(repeating: "plain text\n", count: 20000))
        let counting = CountingSelectionLayout()
        let container = NSTextContainer(size: NSSize(width: 800, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(counting)
        counting.addTextContainer(container)
        let unselected = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        for _ in 0..<20 { engine.highlight(unselected) }
        precondition(counting.backgroundClears == 0, "scrolling without a selection must not scan/remove all document attributes")
        func highlighted(_ location: Int) -> Bool {
            view.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: location, effectiveRange: nil) != nil
        }
        view.string = "猫👩🏽‍💻 猫👩🏽‍💻 猫👩🏽‍💻"
        let queryLength = ("猫👩🏽‍💻" as NSString).length
        view.setSelectedRange(NSRange(location: 0, length: queryLength))
        let originalSelection = view.selectedRanges
        let canUndo = view.undoManager?.canUndo
        view.layoutManager!.addTemporaryAttribute(.foregroundColor, value: NSColor.systemPurple, forCharacterRange: NSRange(location: 0, length: (view.string as NSString).length))
        // AppKit resolves emoji/CJK fallback fonts while preparing layout.
        let original = view.textStorage!.copy() as! NSAttributedString
        engine.highlight(view)
        for offset in [0, queryLength + 1, 2 * (queryLength + 1)] {
            precondition(highlighted(offset), "Every exact Unicode occurrence must highlight")
        }
        let occurrence = view.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: queryLength + 1, effectiveRange: nil) as! NSColor
        precondition(occurrence.alphaComponent == 1 && RegionPalette.hex(occurrence) == "#B7E4C7", "Occurrences use an independent visible opaque green on white")
        precondition(!highlighted(queryLength), "Spaces outside matches must stay clear")
        precondition(view.textStorage!.isEqual(to: original))
        precondition(view.selectedRanges == originalSelection)
        precondition(view.undoManager?.canUndo == canUndo)
        precondition(view.layoutManager!.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor == .systemPurple)
        let beforeGlyphs = view.layoutManager!.numberOfGlyphs
        let beforeRect = view.layoutManager!.boundingRect(forGlyphRange: NSRange(location: 0, length: beforeGlyphs), in: view.textContainer!)
        view.regionPalette = RegionPalette(theme: RegionTheme(mode: "light", backgroundHex: "#FFFFFF"), region: .editor, fallback: NSAppearance(named: .aqua)!, highlights: TextHighlightTheme(selectionHex: "#FFEE88", matchingHex: "#DDAAFF"))
        engine.highlight(view)
        for offset in [0, queryLength + 1, 2 * (queryLength + 1)] {
            let updated = view.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: offset, effectiveRange: nil) as! NSColor
            precondition(RegionPalette.hex(updated) == "#DDAAFF", "Changing matching color repaints every cached occurrence")
        }
        precondition(view.layoutManager!.numberOfGlyphs == beforeGlyphs)
        precondition(view.layoutManager!.boundingRect(forGlyphRange: NSRange(location: 0, length: beforeGlyphs), in: view.textContainer!) == beforeRect)
        precondition(view.textStorage!.isEqual(to: original) && view.selectedRanges == originalSelection && view.undoManager?.canUndo == canUndo)
        precondition(view.layoutManager!.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor == .systemPurple)
        view.string = "cat Cat cat catalog cat"
        view.setSelectedRange(NSRange(location: 0, length: 3))
        engine.highlight(view)
        precondition(highlighted(0) && !highlighted(4) && highlighted(8) && highlighted(12) && highlighted(20))
        view.textStorage!.replaceCharacters(in: NSRange(location: 8, length: 3), with: "dog")
        engine.highlight(view)
        precondition(!highlighted(8) && highlighted(20), "Editing invalidates cached occurrence locations")
        view.setSelectedRange(NSRange(location: 4, length: 0))
        engine.highlight(view)
        precondition(!highlighted(0) && !highlighted(20), "Empty selection clears matches")
        view.setSelectedRange(NSRange(location: 0, length: 3))
        engine.highlight(view)
        engine.clear(view)
        precondition(!highlighted(0))
        engine.highlight(view)
        precondition(highlighted(0), "Highlight works after explicit clear")
        view.string = String(repeating: "x", count: 2048)
        view.setSelectedRange(NSRange(location: 0, length: 2048))
        engine.highlight(view)
        precondition(highlighted(0), "Long exact selections also highlight")
        print("PASS selected occurrence literal Unicode matching, case sensitivity, edit invalidation, clear, selection, storage, undo and foreground preservation")
    }
}
