import AppKit

final class EditorTextView: NSTextView {
    weak var surface: EditorSurface?
    // Tests supply a named private pasteboard; ordinary UI actions use the system pasteboard.
    var tabularPasteboard: NSPasteboard = .general
    var searchMatchRange: NSRange? {
        didSet { if oldValue != searchMatchRange { needsDisplay = true } }
    }
    var searchMatchRanges: [NSRange] = [] {
        didSet { needsDisplay = true }
    }
    private var multipleRanges: [NSValue]?
    private var assigningMultipleRanges = false
    override var selectedRanges: [NSValue] {
        get { multipleRanges ?? super.selectedRanges }
        set {
            let length = (string as NSString).length
            let requested: [NSRange] = newValue.map { $0.rangeValue }
            let valid = requested.filter { range in
                range.location >= 0 && range.location <= length && range.length >= 0 && range.length <= length - range.location
            }
            let candidates = valid.sorted { left, right in
                if left.location == right.location { return left.length > right.length }
                return left.location < right.location
            }
            var normalized: [NSRange] = []
            for range in candidates {
                if let previous = normalized.last,
                   range.location < NSMaxRange(previous) || range == previous {
                    normalized[normalized.count - 1] = NSUnionRange(previous, range)
                } else { normalized.append(range) }
            }
            if normalized.isEmpty { normalized = [NSRange(location: 0, length: 0)] }
            let values = normalized.map { NSValue(range: $0) }
            assigningMultipleRanges = true
            super.selectedRanges = Array(values.prefix(1))
            assigningMultipleRanges = false
            multipleRanges = values.count > 1 ? values : nil
            needsDisplay = true
        }
    }
    // AppKit changes selections through these methods during navigation, undo and IME.
    // A custom multi-selection assignment installs its cache after the native call.
    override func setSelectedRange(_ charRange: NSRange) {
        if !assigningMultipleRanges { clearAdditionalSelections() }
        super.setSelectedRange(charRange)
    }

    override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        if !assigningMultipleRanges { clearAdditionalSelections() }
        super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelectingFlag)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool) {
        if !assigningMultipleRanges { clearAdditionalSelections() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
    }

    private func clearAdditionalSelections() {
        multipleRanges = nil
        surface?.columnSelection = nil
        needsDisplay = true
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard surface?.document.canEdit() != false, surface?.allowsCanonicalInput != false else { return false }
        let length = (string as NSString).length
        guard affectedCharRange.location >= 0, affectedCharRange.location <= length,
              affectedCharRange.length >= 0, affectedCharRange.length <= length - affectedCharRange.location else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard surface?.document.canEdit() != false, surface?.allowsCanonicalInput != false else { return false }
        let length = (string as NSString).length
        guard affectedRanges.allSatisfy({ value in
            let range = value.rangeValue
            return range.location >= 0 && range.location <= length && range.length >= 0 && range.length <= length - range.location
        }) else { return false }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let item = NSMenuItem(title: L("格式化当前内容"), action: #selector(formatFromContextMenu), keyEquivalent: "")
        item.target = self
        item.isEnabled = surface?.document.canEdit() == true && surface?.document.isLargeFile == false
        menu.addItem(item)
        let toggle = NSMenuItem(title: L("表格列对齐"), action: #selector(toggleTableAlignment), keyEquivalent: "")
        toggle.target = self
        toggle.state = surface?.document.tableAlignment == true ? .on : .off
        toggle.isEnabled = surface?.document.isLargeFile == false
        menu.addItem(toggle)
        let append = NSMenuItem(title: L("在右侧粘贴为新列"), action: #selector(appendTableColumns), keyEquivalent: "")
        append.target = self
        append.isEnabled = surface?.canAppendTabular == true
        menu.addItem(append)
        return menu
    }

    @objc func toggleTableAlignment() { surface?.tabularNotice = ""; surface?.document.tableAlignment.toggle() }
    @objc func appendTableColumns() {
        guard let text = tabularPasteboard.string(forType: .string) else { return }
        _ = surface?.appendTabular(text)
    }
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        let before = string
        let value = pboard.string(forType: .string)
        let declared = pboard.types ?? []
        let html = pboard.string(forType: .html)
        let htmlTable = html.map { ($0 as NSString).length <= TabularText.clipboardLimit && $0.range(of: "<table", options: .caseInsensitive) != nil } ?? false
        let explicit = htmlTable || declared.contains { t in
            let name = t.rawValue.lowercased()
            return name.contains("tab-separated-values") || name.contains("microsoft.excel") || name == "com.microsoft.xls"
        }
        let success = super.readSelection(from: pboard, type: type)
        if success, !before.utf8.elementsEqual(string.utf8), explicit, let value, TabularText.simpleTable(value) {
            surface?.document.tableAlignment = true
        }
        return success
    }

    @objc private func formatFromContextMenu() {
        _ = surface?.formatSelectionOrDocument()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option), !event.modifierFlags.contains(.command), let surface, let window {
            window.makeFirstResponder(self)
            let anchor = convert(event.locationInWindow, from: nil)
            surface.configureColumn(from: anchor, to: anchor)
            while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
                surface.configureColumn(from: anchor, to: convert(next.locationInWindow, from: nil))
                if next.type == .leftMouseUp { break }
                _ = autoscroll(with: next)
            }
            return
        }
        surface?.columnSelection = nil
        if event.modifierFlags.contains(.option), event.modifierFlags.contains(.command) {
            let previous = selectedRanges
            super.mouseDown(with: event)
            let candidate = NSValue(range: selectedRange())
            if !previous.contains(candidate) { selectedRanges = previous + [candidate] }
        } else {
            multipleRanges = nil
            super.mouseDown(with: event)
        }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        surface?.jsonCompositionDidBegin()
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if !hasMarkedText() { surface?.compositionDidEnd() }
    }

    override func unmarkText() {
        let wasComposing = hasMarkedText()
        super.unmarkText()
        if wasComposing { surface?.compositionDidEnd() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        surface?.refreshAppearance()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ranges = multipleRanges, let manager = layoutManager, let container = textContainer else { return }
        for value in ranges.dropFirst() {
            let range = value.rangeValue
            guard NSMaxRange(range) <= (string as NSString).length else { continue }
            if range.length > 0 {
                let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
                rect.origin.x += textContainerOrigin.x
                rect.origin.y += textContainerOrigin.y
                (regionPalette?.selection ?? SyntaxTheme.selectionColor(appearance: effectiveAppearance)).withAlphaComponent(0.65).setFill()
                rect.fill(using: .sourceOver)
            } else {
                let rect = firstRect(forCharacterRange: range, actualRange: nil)
                if let window {
                    let local = convert(window.convertFromScreen(rect), from: nil)
                    insertionPointColor.setFill()
                    NSRect(x: local.minX, y: local.minY, width: 1, height: local.height).fill()
                }
            }
        }
    }

    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        let wasComposing = hasMarkedText()
        defer { if wasComposing && !hasMarkedText() { surface?.compositionDidEnd() } }
        let value = (insertString as? NSAttributedString)?.string ?? (insertString as? String) ?? ""
        if !hasMarkedText(), let surface, surface.columnSelection != nil {
            surface.replaceColumn(with: value)
        } else if selectedRanges.count > 1, !hasMarkedText(), let surface {
            surface.replaceSelections(with: value)
        } else { super.insertText(insertString, replacementRange: replacementRange) }
    }

    override func deleteBackward(_ sender: Any?) {
        if surface?.columnSelection != nil { surface?.replaceColumn(with: "", backwardDelete: true); return }
        guard selectedRanges.count > 1, !hasMarkedText() else { return super.deleteBackward(sender) }
        let source = string as NSString
        selectedRanges = selectedRanges.map { value in
            let range = value.rangeValue
            return NSValue(range: range.length > 0 || range.location == 0 ? range : source.rangeOfComposedCharacterSequence(at: range.location - 1))
        }
        surface?.replaceSelections(with: "")
    }

    override func insertTab(_ sender: Any?) {
        guard let settings = surface?.settings else { return super.insertTab(sender) }
        let unit = settings.spaces ? String(repeating: " ", count: max(1, settings.tabWidth)) : "\t"
        if surface?.columnSelection != nil { surface?.replaceColumn(with: unit) }
        else if selectedRange().length > 0 {
            surface?.indent(outdent: false)
        } else {
            insertText(unit, replacementRange: selectedRange())
        }
    }

    override func magnify(with event: NSEvent) {
        guard let surface else { return }
        surface.settings.fontSize = min(48, max(8, surface.settings.fontSize * (1 + Double(event.magnification))))
        surface.apply(surface.settings)
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.control, .command, .option, .shift]) == .control,
           event.charactersIgnoringModifiers == "d", let surface {
            let result = TextTools.apply(.duplicate, to: string, selection: selectedRange(), tabWidth: surface.settings.tabWidth)
            surface.replace(NSRange(location: 0, length: (string as NSString).length), with: result.text)
            surface.select(result.selection)
            return
        }
        if [UInt16(53), 115, 116, 119, 121, 123, 124, 125, 126].contains(event.keyCode) {
            multipleRanges = nil
            surface?.columnSelection = nil
        }
        super.keyDown(with: event)
    }

    override func selectAll(_ sender: Any?) {
        multipleRanges = nil
        surface?.columnSelection = nil
        super.selectAll(sender)
    }

    override func cut(_ sender: Any?) {
        guard selectedRanges.count > 1 else { return super.cut(sender) }
        copy(sender)
        if surface?.columnSelection != nil { surface?.replaceColumn(with: "") }
        else { surface?.replaceSelections(with: "") }
    }

    override func deleteForward(_ sender: Any?) {
        if surface?.columnSelection != nil { surface?.replaceColumn(with: "", forwardDelete: true); return }
        guard selectedRanges.count > 1, !hasMarkedText() else { return super.deleteForward(sender) }
        let source = string as NSString
        selectedRanges = selectedRanges.map { value in
            let range = value.rangeValue
            return NSValue(range: range.length > 0 || range.location >= source.length ? range : source.rangeOfComposedCharacterSequence(at: range.location))
        }
        surface?.replaceSelections(with: "")
    }

    override func copy(_ sender: Any?) {
        guard selectedRanges.count > 1 else { return super.copy(sender) }
        let source = string as NSString
        let parts = selectedRanges.compactMap { value -> String? in
            let range = value.rangeValue
            guard range.location >= 0, NSMaxRange(range) <= source.length else { return nil }
            return source.substring(with: range)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(parts.joined(separator: "\n"), forType: .string)
    }

    override func insertBacktab(_ sender: Any?) { surface?.indent(outdent: true) }

    override func insertNewline(_ sender: Any?) {
        guard surface?.settings.autoIndent == true else { return super.insertNewline(sender) }
        let source = string as NSString
        let line = source.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        let prefix = source.substring(with: NSRange(location: line.location, length: selectedRange().location - line.location))
        let indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
        insertText("\n" + indent, replacementRange: selectedRange())
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard surface?.settings.currentLine == true, let manager = layoutManager,
              let container = textContainer else { return }
        let location = min(selectedRange().location, (string as NSString).length)
        let glyph = manager.glyphIndexForCharacter(at: location)
        let lineRect: NSRect
        if glyph < manager.numberOfGlyphs {
            lineRect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        } else { lineRect = manager.extraLineFragmentRect }
        (regionPalette?.border ?? SyntaxTheme.currentLineBorderColor(appearance: effectiveAppearance)).setStroke()
        let border = NSBezierPath(rect: NSRect(x: 0, y: lineRect.minY + textContainerOrigin.y,
            width: bounds.width, height: max(lineRect.height, font?.pointSize ?? 13)).insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 1
        border.stroke()
        _ = container
    }
}

/// An inactive NSTextView selection is painted gray by AppKit. Draw the search
/// match over that background, before TextKit draws the glyphs.
final class EditorLayoutManager: NSLayoutManager {
    private static let lightOtherMatch = NSColor(srgbRed: 0.74, green: 0.94, blue: 0.75, alpha: 1)
    private static let darkOtherMatch = NSColor(srgbRed: 0.08, green: 0.25, blue: 0.13, alpha: 1)
    private static let lightMatch = NSColor(srgbRed: 0.55, green: 0.90, blue: 0.56, alpha: 1)
    private static let darkMatch = NSColor(srgbRed: 0.10, green: 0.34, blue: 0.18, alpha: 1)

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard glyphsToShow.length > 0,
              let container = textContainer(forGlyphAt: glyphsToShow.location, effectiveRange: nil),
              let editor = container.textView as? EditorTextView else { return }
        let dark = editor.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        let matches = editor.searchMatchRanges
        var lower = 0, upper = matches.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if NSMaxRange(matches[middle]) <= characters.location { lower = middle + 1 }
            else { upper = middle }
        }
        for index in lower..<matches.count {
            let match = matches[index]
            if match.location >= NSMaxRange(characters) { break }
            drawMatch(match, color: dark ? Self.darkOtherMatch : Self.lightOtherMatch,
                      glyphsToShow: glyphsToShow, container: container, origin: origin)
        }
        if let current = editor.searchMatchRange, current == editor.selectedRange() {
            drawMatch(current, color: dark ? Self.darkMatch : Self.lightMatch,
                      glyphsToShow: glyphsToShow, container: container, origin: origin)
        }
    }

    private func drawMatch(_ match: NSRange, color: NSColor, glyphsToShow: NSRange,
                           container: NSTextContainer, origin: NSPoint) {
        guard match.length > 0, NSMaxRange(match) <= (textStorage?.length ?? 0) else { return }
        let glyphs = glyphRange(forCharacterRange: match, actualCharacterRange: nil)
        let visible = NSIntersectionRange(glyphs, glyphsToShow)
        guard visible.length > 0 else { return }
        color.setFill()
        enumerateEnclosingRects(forGlyphRange: visible,
                                withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                in: container) { rect, _ in
            rect.offsetBy(dx: origin.x, dy: origin.y).fill()
        }
    }
}
