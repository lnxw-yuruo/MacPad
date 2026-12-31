import AppKit

@MainActor
final class EditorSurface: NSObject, NSTextViewDelegate {
    unowned let document: EditorDocument
    let scrollView = EditorScrollView()
    let textView: EditorTextView
    let ruler: LineNumberRuler
    lazy var tabular = TabularLayout(surface: self)
    var tabularNotice = "" { didSet { onTabularNotice?(tabularNotice) } }
    var onTabularNotice: ((String) -> Void)?
    var effectiveWrap: Bool { settings.wrap && !(tabular.isActive || tabular.isPreparing) }
    var settings: EditorSettings
    private let undo = UndoManager()
    private var authorizedCompositionOwner: UUID?
    private var externalCompositionSnapshot: (owner: UUID, text: String, selections: [NSValue])?
    var allowsCanonicalInput: Bool {
        document.externalCompositionOwner == nil || document.externalCompositionOwner == authorizedCompositionOwner
    }
    private var jsonDiagnostics: JSONDiagnosticEngine?
    private var jsonCompositionActive = false
    private let highlighter = SyntaxHighlightEngine()
    private let selectionHighlighter = SelectionHighlightEngine()
    private var appearanceObservation: NSKeyValueObservation?
    private var highlightWork: DispatchWorkItem?
    private var initializing = true
    private var deferredAppearanceRefresh = false
    private var attaching = false
    private var attachmentID = UUID()
    private var pendingTabularViewport: (id: UUID, x: Double, y: Double)?
    private var appliedSettings = ""
    private var appliedStyle = ""
    private var themeFallback: NSAppearance { NSApp?.effectiveAppearance ?? scrollView.window?.effectiveAppearance ?? NSAppearance(named: .aqua)! }
    var columnSelection: (lines: ClosedRange<Int>, columns: Range<Int>)?

    init(document: EditorDocument, settings: EditorSettings) {
        self.document = document
        self.settings = settings
        let storage = NSTextStorage()
        let layout = EditorLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 800, height: CGFloat.greatestFiniteMagnitude))
        layout.addTextContainer(container)
        textView = EditorTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        ruler = LineNumberRuler(editor: textView, scrollView: scrollView)
        super.init()
        textView.surface = self
        textView.delegate = self
        textView.isRichText = false
        // Font/color selection is managed by app settings, never the shared rich-text panels.
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.string = document.text
        // SwiftUI already places this view below the window chrome. Traditional
        // tiling reserves a real gutter instead of overlaying rulers on text.
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        // EditorScrollView already places the clip beside the ruler. An
        // automatic ruler inset would let selection scroll into that gutter.
        scrollView.contentView.automaticallyAdjustsContentInsets = false
        scrollView.wantsLayer = true
        scrollView.layer?.masksToBounds = true
        scrollView.contentView.wantsLayer = true
        scrollView.contentView.layer?.masksToBounds = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.verticalRulerView = ruler
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        scrollView.onViewportGeometrySettled = { [weak self] in self?.scrolled() }
        apply(settings)
        let location = min(max(0, document.selection.location), (document.text as NSString).length)
        textView.setSelectedRange(NSRange(location: location, length: min(max(0, document.selection.length), (document.text as NSString).length - location)))
        ruler.updateLines()
        initializing = false
        jsonDiagnostics = JSONDiagnosticEngine(surface: self)
        jsonDiagnosticsChanged()
        appearanceObservation = NSApp?.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshAppearance() }
        }
        scheduleHighlight()
    }

    deinit { NotificationCenter.default.removeObserver(self) }
    func undoManager(for view: NSTextView) -> UndoManager? { document.canEdit() && allowsCanonicalInput ? undo : nil }

    func apply(_ settings: EditorSettings) {
        self.settings = settings
        let palette = settings.palette(for: .editor, fallback: themeFallback)
        let style = "\(settings.fontName)|\(settings.fontSize)|\(settings.lineSpacing)|\(settings.tabWidth)|\(settings.wrap)|\(settings.lineNumbers)|\(settings.invisibles)|\(settings.currentLine)"
        let signature = style + "|" + palette.paletteSignature
        guard signature != appliedSettings, !textView.hasMarkedText() else { return }
        appliedSettings = signature
        if appliedStyle == style {
            applyThemeColors()
            highlighter.viewportDidChange(textView)
            selectionHighlighter.highlight(textView)
            return
        }
        appliedStyle = style
        let selections = textView.selectedRanges
        textView.font = settings.font
        applyThemeColors()
        let paragraph = normalParagraphStyle()
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [.font: settings.font, .foregroundColor: textView.regionPalette?.foreground ?? SyntaxTheme.foregroundColor(appearance: textView.effectiveAppearance), .paragraphStyle: paragraph]
        if let storage = textView.textStorage {
            storage.addAttributes([.font: settings.font, .paragraphStyle: paragraph], range: NSRange(location: 0, length: storage.length))
        }
        textView.layoutManager?.showsInvisibleCharacters = settings.invisibles
        updateTabularWrap()
        tabular.refresh()
        scrollView.hasVerticalRuler = settings.lineNumbers
        scrollView.rulersVisible = settings.lineNumbers
        textView.selectedRanges = selections
        textView.needsDisplay = true
        scheduleHighlight()
    }

    func normalParagraphStyle() -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = max(0, settings.lineSpacing)
        p.tabStops = []
        p.defaultTabInterval = settings.font.maximumAdvancement.width * CGFloat(max(1, settings.tabWidth))
        return p
    }
    func updateTabularWrap() {
        let wrap = effectiveWrap
        textView.isHorizontallyResizable = !wrap
        textView.autoresizingMask = wrap ? [.width] : []
        textView.textContainer?.widthTracksTextView = wrap
        textView.textContainer?.containerSize = NSSize(width: wrap ? max(100, scrollView.contentSize.width) : CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scrollView.hasHorizontalScroller = !wrap
    }
    var canAppendTabular: Bool {
        document.canEdit() && !document.isLargeFile && allowsCanonicalInput && document.externalCompositionOwner == nil && !textView.hasMarkedText() && textView.selectedRanges.count == 1 && columnSelection == nil
    }
    @discardableResult func appendTabular(_ clipboard: String) -> Bool {
        guard canAppendTabular else { tabularNotice = L("当前编辑状态无法按列粘贴，请结束输入法或多光标编辑并确认编辑权限。"); return false }
        do {
            let edit = try TabularText.append(source: textView.string, selection: textView.selectedRange(), clipboard: clipboard)
            textView.breakUndoCoalescing()
            let grouping = undo.groupsByEvent
            if grouping && undo.groupingLevel == 1 { undo.endUndoGrouping() }
            undo.groupsByEvent = false; undo.beginUndoGrouping()
            defer { undo.endUndoGrouping(); undo.groupsByEvent = grouping }
            guard replace(edit.range, with: edit.replacement) else { return false }
            tabularNotice = ""
            document.tableAlignment = true
            return true
        } catch TabularText.Failure.quotedSeparator {
            tabularNotice = L("包含单元格内换行或Tab，请先在Excel中清理或使用普通粘贴")
        } catch TabularText.Failure.selectionOverflow {
            tabularNotice = L("剪贴板行数超过选中行数，请扩大选区或取消选区后重试。")
        } catch {
            tabularNotice = L("按列粘贴超出安全处理预算，或选区无效；正文未修改。")
        }
        return false
    }

    func textDidChange(_ notification: Notification) {
        guard !initializing else { return }
        textView.searchMatchRange = nil
        textView.searchMatchRanges = []
        document.text = textView.string
        tabular.refresh()
        document.selection = textView.selectedRange()
        ruler.updateLines()
        scheduleHighlight()
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !initializing else { return }
        if textView.searchMatchRange != textView.selectedRange() { textView.searchMatchRange = nil }
        document.selection = textView.selectedRange()
        textView.needsDisplay = true
        scheduleHighlight()
    }

    func beginAttachment() -> (id: UUID, offset: Double) {
        attaching = true
        pendingTabularViewport = nil
        attachmentID = UUID()
        return (attachmentID, document.scrollY)
    }

    func restoreViewport(to offset: Double, attachment: UUID) {
        guard attachmentID == attachment else { return }
        if tabular.isPreparing {
            pendingTabularViewport = (attachment, document.scrollX, offset)
            return
        }
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        textView.sizeToFit()
        scrollView.contentView.scroll(to: NSPoint(x: effectiveWrap ? 0 : max(0, document.scrollX), y: max(0, offset)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        attaching = false
        document.scrollX = scrollView.contentView.bounds.origin.x
        document.scrollY = scrollView.contentView.bounds.origin.y
        ruler.needsDisplay = true
        scheduleHighlight()
    }

    func tabularLayoutDidSettle() {
        guard let pending = pendingTabularViewport else { return }
        pendingTabularViewport = nil
        guard pending.id == attachmentID else { return }
        document.scrollX = pending.x
        restoreViewport(to: pending.y, attachment: pending.id)
    }

    @objc private func scrolled() {
        guard !initializing, !attaching, !scrollView.isUpdatingViewportGeometry else { return }
        document.scrollX = scrollView.contentView.bounds.origin.x
        document.scrollY = scrollView.contentView.bounds.origin.y
        ruler.needsDisplay = true
        highlighter.viewportDidChange(textView)
        selectionHighlighter.highlight(textView)
    }

    private func applyThemeColors() {
        let palette = settings.palette(for: .editor, fallback: themeFallback)
        textView.regionPalette = palette
        if textView.appearance?.name != palette.appearance.name { textView.appearance = palette.appearance }
        if scrollView.appearance?.name != palette.appearance.name { scrollView.appearance = palette.appearance }
        let foreground = palette.foreground
        textView.textColor = foreground
        textView.backgroundColor = palette.background
        scrollView.backgroundColor = textView.backgroundColor
        textView.insertionPointColor = foreground
        textView.selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: palette.selectionForeground]
        textView.typingAttributes[.foregroundColor] = foreground
        textView.needsDisplay = true
        ruler.needsDisplay = true
    }

    func refreshAppearance() {
        guard !initializing else { return }
        guard !textView.hasMarkedText() else { deferredAppearanceRefresh = true; return }
        deferredAppearanceRefresh = false
        applyThemeColors()
        highlighter.viewportDidChange(textView)
        selectionHighlighter.highlight(textView)
    }

    func jsonDiagnosticsChanged(composing: Bool = false) {
        jsonDiagnostics?.invalidate(composing: composing || jsonCompositionActive)
    }

    func jsonCompositionDidBegin() {
        jsonCompositionActive = true
        jsonDiagnosticsChanged(composing: true)
    }

    func jumpToJSONDiagnostic() {
        guard case .result(.invalid(let diagnostic)) = document.jsonDiagnosticState else { return }
        select(diagnostic.range)
    }

    func compositionDidEnd() {
        jsonCompositionActive = false
        tabular.refresh()
        jsonDiagnosticsChanged()
        apply(settings)
        if deferredAppearanceRefresh { refreshAppearance() }
        scheduleHighlight()
    }

    func scheduleHighlight() {
        highlightWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.textView.hasMarkedText() else { return }
            self.highlighter.highlight(self.textView, language: self.document.language)
            self.selectionHighlighter.highlight(self.textView)
        }
        highlightWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    @discardableResult
    func formatSelectionOrDocument() -> Bool {
        guard document.canEdit(), !document.isLargeFile, !textView.hasMarkedText() else { return false }
        let selection = textView.selectedRange()
        let source = textView.string as NSString
        let range = selection.length > 0 ? selection : NSRange(location: 0, length: source.length)
        let fragment = source.substring(with: range)
        guard let formatted = try? StructuralFormatter.format(fragment, language: document.language, tabWidth: settings.tabWidth),
              !formatted.utf8.elementsEqual(fragment.utf8) else { return false }
        return replace(range, with: formatted)
    }

    @discardableResult
    func replace(_ range: NSRange, with replacement: String) -> Bool {
        let length = (textView.string as NSString).length
        guard range.location >= 0, range.location <= length, range.length >= 0, range.length <= length - range.location,
              textView.shouldChangeText(in: range, replacementString: replacement) else { return false }
        columnSelection = nil
        textView.textStorage?.replaceCharacters(in: range, with: replacement)
        textView.didChangeText()
        textView.selectedRanges = [NSValue(range: NSRange(location: range.location + (replacement as NSString).length, length: 0))]
        return true
    }

    /// Compare panes keep their own native storage; all actual edits and undo belong here.
    func replaceExternalText(expected: String, text: String, selection: NSRange, owner: UUID?) -> Bool {
        guard document.canEdit(), !textView.hasMarkedText(),
              document.externalCompositionOwner == nil || document.externalCompositionOwner == owner,
              textView.string.utf8.elementsEqual(expected.utf8), document.text.utf8.elementsEqual(expected.utf8),
              selection.location >= 0, selection.location <= text.utf16.count,
              selection.length >= 0, selection.length <= text.utf16.count - selection.location else { return false }
        if expected.utf8.elementsEqual(text.utf8) { textView.setSelectedRange(selection); return true }
        let old = Array(expected.utf16), new = Array(text.utf16)
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        // A shared high surrogate is not a valid replacement boundary.
        if prefix > 0, prefix < old.count, (0xdc00...0xdfff).contains(old[prefix]) { prefix -= 1 }
        var suffix = 0
        while suffix < min(old.count - prefix, new.count - prefix), old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        if suffix > 0, (0xdc00...0xdfff).contains(old[old.count - suffix]) { suffix -= 1 }
        let range = NSRange(location: prefix, length: old.count - prefix - suffix)
        let replacement = (text as NSString).substring(with: NSRange(location: prefix, length: new.count - prefix - suffix))
        authorizedCompositionOwner = owner
        defer { authorizedCompositionOwner = nil }
        let composing = document.externalCompositionOwner != nil
        textView.breakUndoCoalescing()
        // AppKit records the affected selection in its native undo record.
        textView.setSelectedRange(range)
        let groupsByEvent = undo.groupsByEvent
        if !composing {
            if groupsByEvent, undo.groupingLevel == 1 { undo.endUndoGrouping() }
            undo.groupsByEvent = false
            undo.beginUndoGrouping()
        }
        if composing { undo.disableUndoRegistration() }
        let changed = replace(range, with: replacement)
        if composing { undo.enableUndoRegistration() }
        if !composing {
            undo.endUndoGrouping()
            undo.groupsByEvent = groupsByEvent
        }
        if changed { textView.setSelectedRange(selection) }
        textView.breakUndoCoalescing()
        return changed
    }

    func beginExternalComposition(owner: UUID, finish: @escaping () -> Void) -> Bool {
        guard document.canEdit(), !textView.hasMarkedText(), document.externalCompositionOwner == nil,
              textView.string.utf8.elementsEqual(document.text.utf8) else { return false }
        textView.breakUndoCoalescing()
        if undo.groupsByEvent, undo.groupingLevel == 1 { undo.endUndoGrouping() }
        externalCompositionSnapshot = (owner, textView.string, textView.selectedRanges)
        document.externalCompositionOwner = owner
        jsonDiagnosticsChanged(composing: true)
        document.finishExternalComposition = finish
        return true
    }

    func endExternalComposition(owner: UUID) {
        guard document.externalCompositionOwner == owner else { return }
        let snapshot = externalCompositionSnapshot
        externalCompositionSnapshot = nil
        document.externalCompositionOwner = nil
        tabular.refresh()
        jsonDiagnosticsChanged()
        document.finishExternalComposition = nil
        guard let snapshot, snapshot.owner == owner,
              !snapshot.text.utf8.elementsEqual(textView.string.utf8) else { return }
        let groupsByEvent = undo.groupsByEvent
        if groupsByEvent, undo.groupingLevel == 1 { undo.endUndoGrouping() }
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated { target.applySelectionEdit(snapshot.text, selections: snapshot.selections) }
        }
        undo.endUndoGrouping()
        undo.groupsByEvent = groupsByEvent
        textView.breakUndoCoalescing()
    }

    func replaceSelections(with replacement: String) {
        let ranges = textView.selectedRanges.map(\.rangeValue).sorted { $0.location < $1.location }
        let result = NSMutableString(string: textView.string)
        // Validate the entire edit before applying any part; do not discard valid carets.
        guard ranges.allSatisfy({ $0.location >= 0 && $0.location <= result.length && $0.length >= 0 && $0.length <= result.length - $0.location }) else { return }
        for range in ranges.reversed() { result.replaceCharacters(in: range, with: replacement) }
        var delta = 0
        let selections = ranges.map { range in
            let result = NSValue(range: NSRange(location: range.location + delta + (replacement as NSString).length, length: 0))
            delta += (replacement as NSString).length - range.length
            return result
        }
        applySelectionEdit(result as String, selections: selections)
    }

    private func applySelectionEdit(_ text: String, selections: [NSValue], column: (lines: ClosedRange<Int>, columns: Range<Int>)? = nil) {
        guard document.canEdit() else { return }
        let previousText = textView.string
        let previousSelections = textView.selectedRanges.map(\.rangeValue)
        let previousColumn = columnSelection
        textView.breakUndoCoalescing()
        undo.disableUndoRegistration()
        let changed = replace(NSRange(location: 0, length: (previousText as NSString).length), with: text)
        undo.enableUndoRegistration()
        guard changed else { return }
        textView.selectedRanges = selections
        columnSelection = column
        undo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.applySelectionEdit(previousText, selections: previousSelections.map { NSValue(range: $0) }, column: previousColumn)
            }
        }
        textView.breakUndoCoalescing()
    }

    func select(_ range: NSRange, searchMatch: Bool = false) {
        guard NSMaxRange(range) <= (textView.string as NSString).length else { return }
        columnSelection = nil
        textView.selectedRanges = [NSValue(range: range)]
        textView.scrollRangeToVisible(range)
        textView.window?.makeFirstResponder(textView)
        textView.searchMatchRange = searchMatch && range.length > 0 ? range : nil
    }

    private func lineContentsRanges(in text: String) -> [NSRange] {
        let source = text as NSString
        var ranges: [NSRange] = []
        var offset = 0
        while offset < source.length {
            var start = 0, end = 0, contentsEnd = 0
            source.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            ranges.append(NSRange(location: start, length: contentsEnd - start))
            offset = end
            if end == source.length && contentsEnd < end { ranges.append(NSRange(location: end, length: 0)) }
        }
        return ranges.isEmpty ? [NSRange(location: 0, length: 0)] : ranges
    }

    private func columnRanges(in text: String, lines: ClosedRange<Int>, columns: Range<Int>) -> [NSValue] {
        let source = text as NSString
        var ranges: [NSValue] = []
        for (line, contentRange) in lineContentsRanges(in: text).enumerated() {
            guard lines.contains(line) else { continue }
            let value = source.substring(with: contentRange)
            var column = 0
            var utf16 = 0
            var start: Int?
            var end: Int?
            for character in value {
                let width = character == "\t" ? max(1, settings.tabWidth) - column % max(1, settings.tabWidth) : TextTools.displayWidth(character)
                if start == nil, column + width > columns.lowerBound { start = utf16 }
                if end == nil, column >= columns.upperBound { end = utf16 }
                column += width
                utf16 += String(character).utf16.count
            }
            let location = start ?? utf16
            let length = columns.isEmpty ? 0 : max(0, (end ?? utf16) - location)
            ranges.append(NSValue(range: NSRange(location: contentRange.location + location, length: length)))
        }
        return ranges
    }

    func configureColumn(lines: ClosedRange<Int>, columns: Range<Int>) {
        guard !document.tableAlignment else { tabularNotice = L("表格列对齐期间请先关闭对齐再使用矩形编辑。"); return }
        let ranges = columnRanges(in: textView.string, lines: lines, columns: columns)
        if !ranges.isEmpty { textView.selectedRanges = ranges }
        columnSelection = (lines, columns)
    }

    func configureColumn(from start: NSPoint, to end: NSPoint) {
        guard !document.tableAlignment else { tabularNotice = L("表格列对齐期间请先关闭对齐再使用矩形编辑。"); return }
        func position(_ point: NSPoint) -> (line: Int, column: Int) {
            let source = document.text as NSString
            let index = min(source.length, textView.characterIndexForInsertion(at: point))
            let ranges = lineContentsRanges(in: textView.string)
            let line = ranges.lastIndex { $0.location <= index } ?? 0
            let content = ranges[line]
            let text = source.substring(with: NSRange(location: content.location, length: min(index - content.location, content.length)))
            var column = 0
            for character in text {
                column += character == "\t" ? max(1, settings.tabWidth) - column % max(1, settings.tabWidth) : TextTools.displayWidth(character)
            }
            return (line, column)
        }
        let anchor = position(start)
        let head = position(end)
        configureColumn(lines: min(anchor.line, head.line)...max(anchor.line, head.line), columns: min(anchor.column, head.column)..<max(anchor.column, head.column))
    }

    func replaceColumn(with value: String, backwardDelete: Bool = false, forwardDelete: Bool = false) {
        guard let selection = columnSelection else { return }
        var columns = selection.columns
        if backwardDelete && columns.isEmpty && columns.lowerBound > 0 { columns = (columns.lowerBound - 1)..<columns.lowerBound }
        if forwardDelete && columns.isEmpty { columns = columns.lowerBound..<(columns.lowerBound + 1) }
        guard document.canEdit() else { return }
        let source = textView.string as NSString
        let result = NSMutableString(string: textView.string)
        for (line, range) in lineContentsRanges(in: textView.string).enumerated().reversed() where selection.lines.contains(line) {
            let replacement = TextTools.rectangle(in: source.substring(with: range), lines: 0...0, columns: columns, replacement: value, tabWidth: settings.tabWidth)
            result.replaceCharacters(in: range, with: replacement)
        }
        let tabWidth = max(1, settings.tabWidth)
        let nextColumn = value.reduce(columns.lowerBound) { column, character in
            column + (character == "\t" ? tabWidth - column % tabWidth : TextTools.displayWidth(character))
        }
        let nextRanges = columnRanges(in: result as String, lines: selection.lines, columns: nextColumn..<nextColumn)
        applySelectionEdit(result as String, selections: nextRanges, column: (selection.lines, nextColumn..<nextColumn))
    }

    func indent(outdent: Bool) {
        let source = textView.string as NSString
        var range = source.lineRange(for: textView.selectedRange())
        if range.length > 0, NSMaxRange(range) > textView.selectedRange().location,
           textView.selectedRange().length > 0, source.substring(with: NSRange(location: NSMaxRange(range) - 1, length: 1)) == "\n" {
            range.length -= 1
        }
        let unit = settings.spaces ? String(repeating: " ", count: max(1, settings.tabWidth)) : "\t"
        let lines = source.substring(with: range).components(separatedBy: "\n")
        let result = lines.map { line -> String in
            if !outdent { return unit + line }
            if line.hasPrefix("\t") { return String(line.dropFirst()) }
            return String(line.dropFirst(min(max(1, settings.tabWidth), line.prefix { $0 == " " }.count)))
        }.joined(separator: "\n")
        replace(range, with: result)
        textView.selectedRanges = [NSValue(range: NSRange(location: range.location, length: (result as NSString).length))]
    }
}

