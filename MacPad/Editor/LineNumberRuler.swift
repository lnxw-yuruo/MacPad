import AppKit

final class LineNumberRuler: NSRulerView {
    weak var editor: NSTextView?
    var starts = [0]

    init(editor: NSTextView, scrollView: NSScrollView) {
        self.editor = editor
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        wantsLayer = true
        layer?.masksToBounds = true
        clientView = editor
        ruleThickness = 52
    }
    required init(coder: NSCoder) { fatalError("init(coder:) unsupported") }

    func updateLines() {
        guard let editor else { return }
        starts = [0]
        let text = editor.string as NSString
        var position = 0
        while position < text.length {
            position = NSMaxRange(text.lineRange(for: NSRange(location: position, length: 0)))
            if position < text.length { starts.append(position) }
        }
        if editor.string.hasSuffix("\n") || editor.string.hasSuffix("\r") { starts.append(text.length) }
        ruleThickness = max(46, CGFloat(String(starts.count).count * 9 + 20))
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let editor, let manager = editor.layoutManager, let container = editor.textContainer else { return }
        (editor.regionPalette?.background ?? SyntaxTheme.backgroundColor(appearance: effectiveAppearance)).setFill()
        bounds.fill()
        let glyphRange = manager.glyphRange(forBoundingRect: editor.visibleRect, in: container)
        let characters = manager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        var low = 0
        var high = starts.count
        while low < high {
            let middle = (low + high) / 2
            if starts[middle] < characters.location { low = middle + 1 } else { high = middle }
        }
        let first = max(0, low - 1)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: editor.regionPalette?.secondary ?? SyntaxTheme.gutterForegroundColor(appearance: effectiveAppearance)]
        for index in first..<starts.count {
            if starts[index] > NSMaxRange(characters) { break }
            let glyph = manager.glyphIndexForCharacter(at: starts[index])
            let line = glyph < manager.numberOfGlyphs ? manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil) : manager.extraLineFragmentRect
            let point = convert(NSPoint(x: 0, y: line.minY + editor.textContainerOrigin.y), from: editor)
            let label = "\(index + 1)" as NSString
            label.draw(at: NSPoint(x: ruleThickness - label.size(withAttributes: attributes).width - 10, y: point.y), withAttributes: attributes)
        }
    }
}
