import AppKit

/// One running measurement and one latest request; selection/scroll never call this controller.
@MainActor final class TabularLayout {
    private weak var surface: EditorSurface?
    private var worker: Task<Void, Never>?
    private var version = 0
    private var running = false
    private var pending: (text: String, fontName: String, fontSize: CGFloat, version: Int)?
    private(set) var isActive = false
    private(set) var isPreparing = false
    private(set) var revision = 0
    init(surface: EditorSurface) { self.surface = surface }

    func refresh() {
        version += 1
        worker?.cancel()
        guard let s = surface else { return }
        guard !s.textView.hasMarkedText(), s.document.externalCompositionOwner == nil else { pending = nil; return }
        guard s.document.tableAlignment, !s.document.isLargeFile else { pending = nil; restore(); return }
        // A rectangle was calculated with the ordinary fixed-tab geometry. Keep
        // its primary native range and retire the incompatible extra ranges.
        if s.columnSelection != nil {
            let primary = s.textView.selectedRange()
            s.columnSelection = nil
            s.textView.setSelectedRange(primary)
        }
        guard (s.textView.string as NSString).length <= 524_288 else { pending = nil; pause(); return }
        isPreparing = true
        s.updateTabularWrap()
        pending = (s.textView.string, s.settings.font.fontName, s.settings.font.pointSize, version)
        start()
    }
    private func start() {
        guard !running, let request = pending else { return }
        pending = nil; running = true
        worker = Task.detached(priority: .userInitiated) { [weak self] in
            let font = NSFont(name: request.fontName, size: request.fontSize) ?? NSFont.monospacedSystemFont(ofSize: request.fontSize, weight: .regular)
            let result = Self.measure(request.text, font: font)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.running = false; self.worker = nil
                if request.version == self.version, let s = self.surface, !s.textView.hasMarkedText(), s.document.externalCompositionOwner == nil, s.document.tableAlignment {
                    if let result { self.install(result) } else { self.pause() }
                }
                self.start()
            }
        }
    }
    private struct Block { let range: NSRange; let stops: [CGFloat] }
    nonisolated private static func measure(_ text: String, font: NSFont) -> [Block]? {
        let deadline = Date().addingTimeInterval(0.2)
        guard let rows = try? TabularText.rows(text, limit: 524_288) else { return nil }
        var blocks: [Block] = [], widths: [CGFloat] = [], first = 0, end = 0, measured = 0, cells = 0
        func finish() {
            if !widths.isEmpty {
                var x: CGFloat = 0
                let stops = widths.dropLast().map { w -> CGFloat in x += w + max(16, font.pointSize); return x }
                blocks.append(Block(range: NSRange(location: first, length: end-first), stops: stops))
            }
            widths = []
        }
        for row in rows {
            if Task<Never, Never>.isCancelled || Date() > deadline { return nil }
            if row.cells == [""] { finish(); continue }
            if widths.isEmpty { first = row.range.location }
            end = NSMaxRange(row.range)
            if widths.count < row.cells.count { widths += Array(repeating: 0, count: row.cells.count-widths.count) }
            for (i, cell) in row.cells.enumerated() {
                measured += cell.utf16.count; cells += 1
                guard measured <= 262_144, cells <= 50_000 else { return nil }
                widths[i] = max(widths[i], ceil((cell as NSString).size(withAttributes: [.font: font]).width))
                if Task<Never, Never>.isCancelled || Date() > deadline { return nil }
            }
        }
        finish(); return blocks
    }
    private func install(_ blocks: [Block]) {
        guard let s = surface, let storage = s.textView.textStorage else { return }
        let normal = s.normalParagraphStyle()
        storage.beginEditing()
        storage.addAttribute(.paragraphStyle, value: normal, range: NSRange(location: 0, length: storage.length))
        for block in blocks where block.range.length > 0 {
            let style = normal.mutableCopy() as! NSMutableParagraphStyle
            style.baseWritingDirection = .leftToRight
            style.tabStops = block.stops.map { NSTextTab(textAlignment: .left, location: $0, options: [:]) }
            storage.addAttribute(.paragraphStyle, value: style, range: block.range)
        }
        storage.endEditing()
        s.tabularNotice = ""
        isPreparing = false; isActive = true; revision += 1; s.updateTabularWrap()
        s.tabularLayoutDidSettle()
    }
    private func restore() {
        guard let s = surface else { return }
        if isActive, let storage = s.textView.textStorage {
            storage.addAttribute(.paragraphStyle, value: s.normalParagraphStyle(), range: NSRange(location: 0, length: storage.length))
        }
        isPreparing = false; isActive = false; s.updateTabularWrap()
        s.tabularLayoutDidSettle()
    }
    private func pause() {
        restore()
        surface?.tabularNotice = L("表格列对齐已暂停：内容超出安全排版预算。可缩小内容后重新开启。")
    }
}
