import AppKit
import SwiftUI

struct FileComparisonScrollView: NSViewRepresentable {
    @ObservedObject var model: FileComparisonModel
    func makeNSView(context: Context) -> ComparisonSplitView { ComparisonSplitView(model: model) }
    func updateNSView(_ view: ComparisonSplitView, context: Context) { view.update() }
}

/// Match the main editor's stable document coordinates without replacing comparison height limits.
@MainActor
final class ComparisonScrollView: NSScrollView {
    private(set) var isUpdatingViewportGeometry = false
    var onViewportGeometrySettled: (() -> Void)?
    override func tile() {
        let nested = isUpdatingViewportGeometry
        let origin = contentView.bounds.origin
        isUpdatingViewportGeometry = true
        super.tile()
        fitDocumentOrigin()
        if !nested { restoreOrigin(origin) }
        isUpdatingViewportGeometry = nested
        if !nested { onViewportGeometrySettled?() }
    }
    override func layout() {
        let nested = isUpdatingViewportGeometry
        let origin = contentView.bounds.origin
        isUpdatingViewportGeometry = true
        super.layout()
        super.tile()
        fitDocumentOrigin()
        if !nested { restoreOrigin(origin) }
        isUpdatingViewportGeometry = nested
        if !nested { onViewportGeometrySettled?() }
    }
    private func restoreOrigin(_ origin: NSPoint) {
        contentView.scroll(to: NSPoint(x: max(0, origin.x), y: max(0, origin.y)))
        reflectScrolledClipView(contentView)
    }
    private func fitDocumentOrigin() {
        if hasVerticalRuler, rulersVisible, let ruler = verticalRulerView {
            let current = contentView.frame
            let leading = max(current.minX, ruler.frame.maxX)
            let frame = NSRect(x: leading, y: current.minY, width: max(0, current.maxX - leading), height: current.height)
            if contentView.frame != frame { contentView.frame = frame }
        }
        guard let documentView, documentView.frame.origin != .zero else { return }
        var frame = documentView.frame
        frame.origin = .zero
        documentView.frame = frame
    }
}

/// Native source editors share an aligned row coordinate system with the virtual merge gutter.
@MainActor
final class ComparisonSplitView: NSView {
    let model: FileComparisonModel
    let leftScroll = ComparisonScrollView()
    let rightScroll = ComparisonScrollView()
    let gutter = NSView()
    let leftRows: ComparisonRowsView
    let rightRows: ComparisonRowsView
    private var syncing = false
    private var resizingDocuments = false
    private(set) var documentResizePassCount = 0
    private(set) var documentConstraintUpdateCount = 0
    private(set) var documentFrameUpdateCount = 0
    private var navigationID = -1
    private var measuredLeftText: String?
    private var measuredRightText: String?
    private var leftUnits = 0
    private var rightUnits = 0
    private var observations: [NSObjectProtocol] = []
    private var actions: [ComparisonApplyAction] = []
    private(set) var rowHeight: CGFloat = 22

    init(model: FileComparisonModel) {
        self.model = model
        leftRows = ComparisonRowsView(model: model, side: .left)
        rightRows = ComparisonRowsView(model: model, side: .right)
        super.init(frame: .zero)
        for (scroll, rows) in [(leftScroll, leftRows), (rightScroll, rightRows)] {
            scroll.automaticallyAdjustsContentInsets = false
            scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
            scroll.wantsLayer = true
            scroll.layer?.masksToBounds = true
            scroll.contentView.wantsLayer = true
            scroll.contentView.layer?.masksToBounds = true
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = false
            scroll.documentView = rows
            let ruler = ComparisonLineNumberRuler(editor: rows, scrollView: scroll)
            scroll.verticalRulerView = ruler
            scroll.hasVerticalRuler = true
            scroll.rulersVisible = true
            rows.ruler = ruler
            ruler.updateLines()
            scroll.contentView.postsBoundsChangedNotifications = true
            addSubview(scroll)
            observations.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self, weak scroll] _ in
                MainActor.assumeIsolated { if let scroll, !scroll.isUpdatingViewportGeometry { self?.synchronize(from: scroll) } }
            })
            scroll.onViewportGeometrySettled = { [weak self, weak scroll] in
                guard let self, let scroll else { return }
                self.resizeDocuments()
                self.synchronize(from: scroll)
            }
        }
        addSubview(gutter)
        update()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { observations.forEach(NotificationCenter.default.removeObserver) }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let middle: CGFloat = 64
        let width = max(0, (bounds.width - middle) / 2)
        leftScroll.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        gutter.frame = NSRect(x: width, y: 0, width: middle, height: bounds.height)
        rightScroll.frame = NSRect(x: width + middle, y: 0, width: width, height: bounds.height)
        resizeDocuments()
        updateButtons()
    }
    func update() {
        let font = model.settings.font
        if let result = model.result {
            if measuredLeftText != result.leftText {
                measuredLeftText = result.leftText
                leftUnits = result.leftLines.lazy.map { $0.text.utf16.count }.max() ?? 0
            }
            if measuredRightText != result.rightText {
                measuredRightText = result.rightText
                rightUnits = result.rightLines.lazy.map { $0.text.utf16.count }.max() ?? 0
            }
            leftRows.lineNumberWidth = max(48, CGFloat(String(result.leftLines.count).count) * font.maximumAdvancement.width + 16)
            rightRows.lineNumberWidth = max(48, CGFloat(String(result.rightLines.count).count) * font.maximumAdvancement.width + 16)
        }
        rowHeight = max(26, ceil(font.ascender - font.descender + max(0, model.settings.lineSpacing) + 6))
        for rows in [leftRows, rightRows] {
            rows.rowHeight = rowHeight
            rows.synchronize()
            rows.setAccessibilityLabel(rows.side == .left ? L("左侧文件") : L("右侧文件"))
            rows.needsDisplay = true
        }
        resizeDocuments()
        if navigationID != model.navigationID {
            navigationID = model.navigationID
            if let row = model.targetRow {
                leftScroll.contentView.scroll(to: NSPoint(x: leftScroll.contentView.bounds.minX, y: ComparisonRowsView.baseInset + CGFloat(row) * rowHeight))
                leftScroll.reflectScrolledClipView(leftScroll.contentView)
                synchronize(from: leftScroll)
            }
        }
        updateButtons()
    }
    private func resizeDocuments() {
        guard !resizingDocuments else { return }
        resizingDocuments = true
        documentResizePassCount += 1
        let nestedSync = syncing
        syncing = true
        defer { resizingDocuments = false; syncing = nestedSync }
        let y = max(0, leftScroll.contentView.bounds.minY)
        let alignedHeight = CGFloat(model.result?.rows.count ?? 0) * rowHeight + 2 * ComparisonRowsView.baseInset
        let hasEOFLine = [leftRows.string, rightRows.string].contains { $0.hasSuffix("\n") || $0.hasSuffix("\r") }
        let height = max(leftScroll.contentSize.height, rightScroll.contentSize.height,
                         alignedHeight + (hasEOFLine ? rowHeight : 0),
                         leftRows.minimumDocumentHeight, rightRows.minimumDocumentHeight)
        for (scroll, rows, units) in [(leftScroll, leftRows, leftUnits), (rightScroll, rightRows, rightUnits)] {
            let width = CGFloat(units) * max(1, model.settings.font.maximumAdvancement.width) + 32
            // TextKit's sizeToFit otherwise discards trailing virtual rows after ensureLayout.
            // Both limits also avoid doubling a leading gap through the symmetric text inset.
            let minimum = NSSize(width: 0, height: height)
            let maximum = NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)
            if rows.minSize != minimum || rows.maxSize != maximum {
                documentConstraintUpdateCount += 1
                rows.minSize = .zero
                rows.maxSize = maximum
                rows.minSize = minimum
            }
            let frame = NSRect(origin: .zero, size: NSSize(width: max(scroll.contentSize.width, width), height: height))
            if rows.frame != frame {
                documentFrameUpdateCount += 1
                rows.frame = frame
            }
        }
        let maxY = max(0, min(height - leftScroll.contentSize.height, height - rightScroll.contentSize.height))
        for scroll in [leftScroll, rightScroll] {
            scroll.contentView.scroll(to: NSPoint(x: max(0, scroll.contentView.bounds.minX), y: min(y, maxY)))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
    private func synchronize(from scroll: NSScrollView) {
        guard !syncing else { return }
        syncing = true
        let other = scroll === leftScroll ? rightScroll : leftScroll
        other.contentView.scroll(to: NSPoint(x: other.contentView.bounds.minX, y: scroll.contentView.bounds.minY))
        other.reflectScrolledClipView(other.contentView)
        leftRows.needsDisplay = true
        rightRows.needsDisplay = true
        leftRows.ruler?.needsDisplay = true
        rightRows.ruler?.needsDisplay = true
        updateButtons()
        syncing = false
    }
    private func updateButtons() {
        gutter.subviews.forEach { $0.removeFromSuperview() }
        actions.removeAll(keepingCapacity: true)
        guard let result = model.result, !result.rows.isEmpty, rowHeight > 0 else { return }
        let top = leftScroll.contentView.bounds.minY
        let first = max(0, Int(top / rowHeight))
        let last = min(result.rows.count, Int(ceil((top + bounds.height) / rowHeight)))
        guard first < last else { return }
        var visible = Set<Int>()
        for row in first..<last { if let hunk = result.rows[row].hunkIndex { visible.insert(hunk) } }
        let canMergeLeft = model.canMergeLeft
        let canMergeRight = model.canMergeRight
        for index in visible.sorted() where result.hunks.indices.contains(index) {
            let hunk = result.hunks[index]
            let y = min(max(ComparisonRowsView.baseInset + CGFloat(hunk.rows.lowerBound) * rowHeight - top, 0), max(0, bounds.height - 24))
            for (offset, direction, label, enabled) in [
                (0, FileComparisonDirection.rightToLeft, "←", canMergeLeft),
                (32, FileComparisonDirection.leftToRight, "→", canMergeRight)
            ] {
                let action = ComparisonApplyAction { [weak model] in model?.applyHunk(index, direction: direction) }
                actions.append(action)
                let button = NSButton(title: label, target: action, action: #selector(ComparisonApplyAction.invoke))
                button.bezelStyle = .smallSquare
                button.controlSize = .small
                button.image = NSImage(systemSymbolName: direction == .leftToRight ? "arrow.right" : "arrow.left", accessibilityDescription: nil)
                button.imagePosition = .imageOnly
                button.frame = NSRect(x: offset, y: Int(bounds.height - y - 24), width: 30, height: 24)
                button.isEnabled = enabled && !model.isComputing
                button.toolTip = direction == .leftToRight ? L("应用到右侧") : L("应用到左侧")
                button.setAccessibilityLabel(button.toolTip)
                gutter.addSubview(button)
            }
        }
    }
}

@MainActor
private final class ComparisonApplyAction: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke() { action() }
}

/// Each pane owns its storage. Only validated edits enter the document's canonical undo stack.
@MainActor
final class ComparisonRowsView: NSTextView, NSTextViewDelegate {
    static let baseInset: CGFloat = 4
    let model: FileComparisonModel
    let side: FileComparisonSide
    var rowHeight: CGFloat = 26
    var lineNumberWidth: CGFloat = 48
    weak var ruler: ComparisonLineNumberRuler?
    private(set) var minimumDocumentHeight: CGFloat = 0
    private var documentID: UUID?
    private var lastSyncedText = ""
    private var synchronizing = false
    private var layoutRevision: Int?
    private var alignedRevision: Int?
    private var layoutFont: NSFont?
    private var layoutHeight: CGFloat = 0
    private var layoutTabWidth: Int?
    private var compositionOwner: UUID?
    private var inputDepth = 0
    private var needsSourceSync = false
    private var highlightedRange = NSRange(location: 0, length: 0)
    private var differencePalette: ComparisonDifferencePalette?
    private let syntaxQueue = DispatchQueue(label: "MacPad.comparison-syntax", qos: .userInitiated)
    private var syntaxTokens: [SyntaxToken] = []
    private var syntaxLanguage = ""
    private var syntaxSource = ""
    private var syntaxGeneration = 0

    init(model: FileComparisonModel, side: FileComparisonSide) {
        self.model = model
        self.side = side
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = false
        let container = NSTextContainer(containerSize: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        super.init(frame: .zero, textContainer: container)
        delegate = self
        isRichText = false
        // Keep foreground/selection updates from writing into an active background color well.
        usesFontPanel = false
        importsGraphics = false
        allowsUndo = false
        // The split owns both document dimensions; native sizeToFit would lay out the full source during assignment.
        isHorizontallyResizable = false
        isVerticallyResizable = false
        autoresizingMask = []
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = NSSize(width: 8, height: Self.baseInset)
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        smartInsertDeleteEnabled = false
        setAccessibilityElement(true)
        synchronize()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private var source: EditorDocument? { side == .left ? model.leftDocument : model.rightDocument }
    override var undoManager: UndoManager? {
        guard inputDepth == 0, let documentID else { return nil }
        return model.inputUndoManager(side, documentID: documentID)
    }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted, let documentID { model.focusInput(side, documentID: documentID) }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        finishInputComposition()
        return super.resignFirstResponder()
    }
    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard !synchronizing, let documentID, source?.id == documentID,
              source?.text.utf8.elementsEqual(lastSyncedText.utf8) == true,
              model.canEditSource(side, documentID: documentID, owner: compositionOwner) else { return false }
        return super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
    }
    func textDidChange(_ notification: Notification) {
        guard !synchronizing, let documentID else { return }
        if model.replaceSourceText(side, documentID: documentID, expectedText: lastSyncedText,
                                   newText: string, selection: selectedRange(), owner: compositionOwner) {
            lastSyncedText = string
            layoutRevision = nil
            alignedRevision = nil
            ruler?.updateLines()
        } else {
            needsSourceSync = true
            if !hasMarkedText() { synchronize() }
        }
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard !synchronizing, let documentID, source?.text.utf8.elementsEqual(string.utf8) == true else { return }
        model.selectInputRange(side, documentID: documentID, range: selectedRange(), owner: compositionOwner)
    }
    override func insertText(_ insertString: Any, replacementRange: NSRange) {
        inputDepth += 1
        super.insertText(insertString, replacementRange: replacementRange)
        inputDepth -= 1
        if !hasMarkedText() { endComposition() }
    }
    override func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if compositionOwner == nil {
            guard let documentID else { return }
            let owner = UUID()
            guard model.beginInputComposition(side, documentID: documentID, owner: owner, finish: { [weak self] in self?.finishInputComposition() }) else { return }
            compositionOwner = owner
        }
        inputDepth += 1
        super.setMarkedText(value, selectedRange: selectedRange, replacementRange: replacementRange)
        inputDepth -= 1
        if !hasMarkedText() { endComposition() }
    }
    override func unmarkText() {
        super.unmarkText()
        if inputDepth == 0 { endComposition() }
    }
    func finishInputComposition() {
        if hasMarkedText() { super.unmarkText() }
        endComposition()
    }
    private func endComposition() {
        guard let owner = compositionOwner, let documentID else { return }
        compositionOwner = nil
        model.endInputComposition(documentID: documentID, owner: owner)
        layoutRevision = nil
        synchronize()
    }
    @objc func undo(_ sender: Any?) { finishInputComposition(); model.undo(side); synchronize() }
    @objc func redo(_ sender: Any?) { finishInputComposition(); model.inputUndoManager(side, documentID: documentID ?? UUID())?.redo(); synchronize() }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "z" {
            if event.modifierFlags.contains(.shift) { redo(nil) } else { undo(nil) }
        } else {
            inputDepth += 1
            super.keyDown(with: event)
            inputDepth -= 1
            if !hasMarkedText() { endComposition() }
        }
    }
    override func deleteBackward(_ sender: Any?) {
        inputDepth += 1
        super.deleteBackward(sender)
        inputDepth -= 1
        if !hasMarkedText() { endComposition() }
    }
    override func deleteForward(_ sender: Any?) {
        inputDepth += 1
        super.deleteForward(sender)
        inputDepth -= 1
        if !hasMarkedText() { endComposition() }
    }
    override func paste(_ sender: Any?) {
        inputDepth += 1
        super.paste(sender)
        inputDepth -= 1
        if !hasMarkedText() { endComposition() }
    }
    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        inputDepth += 1
        defer {
            inputDepth -= 1
            if !hasMarkedText() { endComposition() }
        }
        return super.readSelection(from: pasteboard, type: type)
    }
    override func cut(_ sender: Any?) {
        inputDepth += 1
        super.cut(sender)
        inputDepth -= 1
        if !hasMarkedText() { endComposition() }
    }
    override func insertTab(_ sender: Any?) {
        let settings = model.settings
        insertText(settings.spaces ? String(repeating: " ", count: max(1, settings.tabWidth)) : "\t", replacementRange: selectedRange())
    }
    override func insertNewline(_ sender: Any?) {
        var indent = ""
        if model.settings.autoIndent {
            let text = string as NSString
            let line = text.lineRange(for: NSRange(location: selectedRange().location, length: 0))
            let prefix = text.substring(with: NSRange(location: line.location, length: selectedRange().location - line.location))
            indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
        }
        insertText("\n" + indent, replacementRange: selectedRange())
    }
    func synchronize() {
        // Native marked text and its attributes must survive asynchronous diff publications.
        guard !hasMarkedText(), compositionOwner == nil else { return }
        synchronizing = true
        defer { synchronizing = false }
        let target = source
        let changedIdentity = documentID != target?.id
        let text = target?.text ?? ""
        let changedText = !string.utf8.elementsEqual(text.utf8)
        let selection = changedText || changedIdentity ? (target?.selection ?? NSRange(location: 0, length: 0)) : selectedRange()
        let clipOrigin = enclosingScrollView?.contentView.bounds.origin
        documentID = target?.id
        isEditable = target.map { model.canEditSource(side, documentID: $0.id) } ?? false
        isSelectable = target != nil
        if changedText || changedIdentity || needsSourceSync {
            string = text
            setSelectedRange(NSRange(location: min(selection.location, (text as NSString).length), length: min(selection.length, max(0, (text as NSString).length - min(selection.location, (text as NSString).length)))))
            layoutRevision = nil
            alignedRevision = nil
            ruler?.updateLines()
        }
        lastSyncedText = text
        needsSourceSync = false
        let language = target?.language ?? "Plain Text"
        if syntaxLanguage != language || !syntaxSource.utf8.elementsEqual(text.utf8) {
            scheduleSyntaxHighlight(text: text, language: language)
        }
        let palette = model.settings.palette(for: .editor, fallback: effectiveAppearance)
        differencePalette = ComparisonDifferencePalette(background: palette.background,
                                                         foreground: palette.foreground,
                                                         custom: model.settings.comparisonDifferenceTheme)
        regionPalette = palette
        backgroundColor = palette.background
        textColor = palette.foreground
        insertionPointColor = palette.foreground
        selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: palette.selectionForeground]
        if layoutRevision != model.comparisonRevision || layoutFont != model.settings.font || layoutHeight != rowHeight || layoutTabWidth != model.settings.tabWidth
            || (model.result != nil && alignedRevision != model.comparisonRevision) {
            applyLayout()
        }
        if let clipOrigin { enclosingScrollView?.contentView.scroll(to: clipOrigin) }
        ruler?.needsDisplay = true
    }
    private func applyLayout() {
        guard let storage = textStorage else { return }
        alignedRevision = nil
        let font = model.settings.font
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = rowHeight
        paragraph.maximumLineHeight = rowHeight
        paragraph.lineBreakMode = .byClipping
        paragraph.tabStops = []
        paragraph.defaultTabInterval = max(1, font.maximumAdvancement.width) * CGFloat(max(1, model.settings.tabWidth))
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor ?? .textColor, .paragraphStyle: paragraph]
        storage.beginEditing()
        storage.setAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        typingAttributes = attributes
        textContainerInset = NSSize(width: 8, height: Self.baseInset)
        minimumDocumentHeight = CGFloat((string as NSString).components(separatedBy: "\n").count) * rowHeight + 2 * Self.baseInset
        if let result = model.result, (side == .left ? result.leftText : result.rightText).utf8.elementsEqual(string.utf8) {
            let lines = side == .left ? result.leftLines : result.rightLines
            var previousRow = -1
            for (index, row) in result.rows.enumerated() {
                guard let lineIndex = side == .left ? row.leftLine : row.rightLine, lines.indices.contains(lineIndex) else { continue }
                let gap = index - previousRow - 1
                if lineIndex == 0 {
                    textContainerInset.height = Self.baseInset + CGFloat(gap) * rowHeight
                } else if gap > 0 {
                    let spaced = paragraph.mutableCopy() as! NSMutableParagraphStyle
                    spaced.paragraphSpacingBefore = CGFloat(gap) * rowHeight
                    storage.addAttribute(.paragraphStyle, value: spaced, range: lines[lineIndex].range)
                }
                previousRow = index
            }
            minimumDocumentHeight = CGFloat(result.rows.count) * rowHeight + 2 * Self.baseInset
            alignedRevision = model.comparisonRevision
        }
        storage.endEditing()
        layoutRevision = model.comparisonRevision
        layoutFont = font
        layoutHeight = rowHeight
        layoutTabWidth = model.settings.tabWidth
    }
    override func draw(_ dirtyRect: NSRect) {
        updateVisibleSyntax()
        updateVisibleHighlights()
        super.draw(dirtyRect)
    }
    private func scheduleSyntaxHighlight(text: String, language: String) {
        syntaxGeneration &+= 1
        let generation = syntaxGeneration
        syntaxLanguage = language
        syntaxSource = text
        syntaxTokens = []
        guard SyntaxParser.supportedLanguages.contains(language.lowercased()), text.utf8.count <= 2 * 1024 * 1024 else {
            needsDisplay = true
            return
        }
        syntaxQueue.async { [weak self] in
            guard let self else { return }
            let tokens = SyntaxParser().tokens(source: text, language: language)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.syntaxGeneration == generation,
                      self.syntaxSource.utf8.elementsEqual(text.utf8), self.syntaxLanguage == language else { return }
                self.syntaxTokens = tokens
                self.needsDisplay = true
            }
        }
    }
    private func updateVisibleSyntax() {
        guard let manager = layoutManager, let storage = textStorage, storage.length > 0 else { return }
        let origin = textContainerOrigin
        let rect = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: rect, in: textContainer!)
        let visible = NSIntersectionRange(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil),
                                          NSRange(location: 0, length: storage.length))
        guard visible.length > 0 else { return }
        manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: visible)
        guard !syntaxTokens.isEmpty else { return }
        let palette = regionPalette
        for token in syntaxTokens {
            let range = NSIntersectionRange(visible, token.range)
            guard range.length > 0 else { continue }
            manager.addTemporaryAttribute(.foregroundColor,
                                          value: palette?.syntaxColor(for: token.role) ?? SyntaxTheme.color(for: token.role, appearance: effectiveAppearance),
                                          forCharacterRange: range)
        }
    }
    private func updateVisibleHighlights() {
        guard !hasMarkedText(), let manager = layoutManager else { return }
        let full = NSRange(location: 0, length: (string as NSString).length)
        let old = NSIntersectionRange(highlightedRange, full)
        if old.length > 0 { manager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old) }
        highlightedRange = NSRange(location: 0, length: 0)
        guard alignedRevision == model.comparisonRevision, let result = model.result, let differencePalette else { return }
        let first = max(0, Int(max(0, visibleRect.minY - Self.baseInset) / rowHeight))
        let last = min(result.rows.count, Int(ceil(max(0, visibleRect.maxY - Self.baseInset) / rowHeight)))
        guard first < last else { return }
        let lines = side == .left ? result.leftLines : result.rightLines
        var lower = full.length, upper = 0
        for index in first..<last {
            let row = result.rows[index]
            guard let line = side == .left ? row.leftLine : row.rightLine, lines.indices.contains(line) else { continue }
            lower = min(lower, lines[line].range.location)
            upper = max(upper, NSMaxRange(lines[line].range))
            for highlight in side == .left ? row.leftHighlights : row.rightHighlights {
                let range = NSIntersectionRange(NSRange(location: lines[line].contentRange.location + highlight.location, length: highlight.length), full)
                if range.length > 0 {
                    manager.addTemporaryAttribute(.backgroundColor,
                                                  value: differencePalette.inlineColor(for: side),
                                                  forCharacterRange: range)
                }
            }
        }
        if upper > lower { highlightedRange = NSRange(location: lower, length: upper - lower) }
    }
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard alignedRevision == model.comparisonRevision, let result = model.result, let differencePalette else { return }
        let first = max(0, Int(max(0, rect.minY - Self.baseInset) / rowHeight))
        let last = min(result.rows.count, Int(ceil(max(0, rect.maxY - Self.baseInset) / rowHeight)))
        guard first < last else { return }
        for index in first..<last {
            let row = result.rows[index]
            let lineRect = NSRect(x: 0, y: Self.baseInset + CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight)
            if row.kind != .equal {
                differencePalette.rowColor(for: row.kind, side: side).setFill()
                lineRect.fill()
            }
            if row.hunkIndex != nil && row.hunkIndex == model.selectedHunk {
                (regionPalette?.secondary ?? .secondaryLabelColor).withAlphaComponent(0.6).setFill()
                NSRect(x: visibleRect.minX, y: lineRect.minY, width: 2, height: rowHeight).fill()
            }
        }
    }
}

/// Paragraph spacing belongs to the allocated fragment, not to the visible glyph row.
/// Use the glyph's used rectangle, and convert the viewport into text-container coordinates.
@MainActor
final class ComparisonLineNumberRuler: NSRulerView {
    weak var editor: NSTextView?
    private(set) var starts = [0]
    init(editor: NSTextView, scrollView: NSScrollView) {
        self.editor = editor
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = editor
        ruleThickness = 52
    }
    required init(coder: NSCoder) { fatalError("init(coder:) unsupported") }
    func updateLines() {
        guard let editor else { return }
        starts = [0]
        let text = editor.string as NSString
        var at = 0
        while at < text.length {
            at = NSMaxRange(text.lineRange(for: NSRange(location: at, length: 0)))
            if at < text.length { starts.append(at) }
        }
        if editor.string.hasSuffix("\n") || editor.string.hasSuffix("\r") { starts.append(text.length) }
        ruleThickness = max(46, CGFloat(String(starts.count).count * 9 + 20))
        needsDisplay = true
    }
    func labelY(forLine index: Int) -> CGFloat? {
        guard starts.indices.contains(index), let editor, let manager = editor.layoutManager else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: starts[index])
        let rect = glyph < manager.numberOfGlyphs ? manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil) : manager.extraLineFragmentRect
        return rect.minY + editor.textContainerOrigin.y
    }
    func visibleLineNumbers() -> [Int] {
        guard let editor, let manager = editor.layoutManager, let container = editor.textContainer else { return [] }
        let origin = editor.textContainerOrigin
        let viewport = editor.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = manager.glyphRange(forBoundingRect: viewport, in: container)
        let chars = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] < chars.location { low = mid + 1 } else { high = mid }
        }
        var visible: [Int] = []
        for index in max(0, low - 1)..<starts.count {
            if starts[index] > NSMaxRange(chars) { break }
            if let y = labelY(forLine: index), y >= editor.visibleRect.minY - 1, y < editor.visibleRect.maxY { visible.append(index + 1) }
        }
        return visible
    }
    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let editor else { return }
        (editor.regionPalette?.background ?? .textBackgroundColor).setFill(); bounds.fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: editor.regionPalette?.secondary ?? .secondaryLabelColor]
        for number in visibleLineNumbers() {
            guard let y = labelY(forLine: number - 1) else { continue }
            let point = convert(NSPoint(x: 0, y: y), from: editor)
            let label = String(number) as NSString
            label.draw(at: NSPoint(x: ruleThickness - label.size(withAttributes: attributes).width - 10, y: point.y), withAttributes: attributes)
        }
    }
}
