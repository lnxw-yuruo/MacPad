import AppKit
import SwiftUI

struct VirtualLogScroll: NSViewRepresentable {
    let file: MappedLogFile
    let index: MappedLogIndex?
    let targetLine: UInt64?
    let navigationID: Int
    var theme: RegionPalette? = nil
    var onLineChanged: (UInt64) -> Void
    var onStatus: (String) -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true
        scroll.contentView.wantsLayer = true
        scroll.contentView.layer?.masksToBounds = true
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor
        let document = VirtualLogDocumentView(file: file)
        scroll.documentView = document
        document.connect(to: scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let document = scroll.documentView as? VirtualLogDocumentView else { return }
        document.applyTheme(theme)
        document.onLineChanged = onLineChanged
        document.onStatus = onStatus
        document.update(index: index)
        if context.coordinator.navigationID != navigationID {
            context.coordinator.navigationID = navigationID
            if let targetLine { document.go(to: targetLine) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var navigationID = -1 }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? VirtualLogDocumentView)?.stop()
    }
}

/// Native scrolling covers a virtual line-height document. Only viewport rows are decoded and drawn.
@MainActor final class VirtualLogDocumentView: NSView {
    private var theme: RegionPalette?
    private let file: MappedLogFile
    private var index: MappedLogIndex?
    private var rows = [MappedLogRow]()
    private var renderedRange: Range<UInt64> = 1..<1
    private var requestedTop: UInt64?
    private var loadTask: Task<Void, Never>?
    private var fontSize: CGFloat = 12
    private var totalLines: UInt64 = 1
    private var selectedRows: ClosedRange<Int>?
    private var selectionAnchor: Int?
    private var lastReportedLine: UInt64?
    private weak var scroll: NSScrollView?
    var onLineChanged: (UInt64) -> Void = { _ in }
    var onStatus: (String) -> Void = { _ in }
    private var lineHeight: CGFloat { ceil(fontSize * 1.55) }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(file: MappedLogFile) {
        self.file = file
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 680))
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("UTF-8 只读日志")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    deinit { NotificationCenter.default.removeObserver(self) }

    func connect(to scroll: NSScrollView) {
        self.scroll = scroll
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        resizeDocument()
        requestVisibleRows(force: true)
    }

    func applyTheme(_ palette: RegionPalette?) {
        guard theme?.paletteSignature != palette?.paletteSignature else { return }
        theme = palette
        appearance = palette?.appearance
        scroll?.appearance = palette?.appearance
        scroll?.backgroundColor = palette?.background ?? .textBackgroundColor
        needsDisplay = true
    }

    func stop() { loadTask?.cancel() }

    func update(index: MappedLogIndex?) {
        let changed = self.index?.scannedBytes != index?.scannedBytes || self.index?.isComplete != index?.isComplete
        self.index = index
        totalLines = file.estimatedLineCount(index: index)
        resizeDocument()
        if changed { requestVisibleRows(force: true) }
    }

    func go(to line: UInt64) {
        guard let scroll else { return }
        let line = min(max(1, line), totalLines)
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX,
                                               y: CGFloat(line - 1) * lineHeight))
        scroll.reflectScrolledClipView(scroll.contentView)
        requestVisibleRows(force: true)
    }

    private func resizeDocument() {
        guard let scroll else { return }
        let height = max(scroll.contentSize.height, CGFloat(totalLines) * lineHeight + 16)
        let width = max(scroll.contentSize.width, frame.width)
        if frame.height != height || frame.width != width { setFrameSize(NSSize(width: width, height: height)) }
        scroll.lineScroll = lineHeight
        scroll.pageScroll = max(lineHeight, scroll.contentSize.height - lineHeight * 2)
    }

    @objc private func boundsChanged() {
        requestVisibleRows(force: false)
        needsDisplay = true
    }

    private func requestVisibleRows(force: Bool) {
        guard let scroll else { return }
        let first = min(totalLines, UInt64(max(0, floor(scroll.contentView.bounds.minY / lineHeight))) + 1)
        let count = max(1, Int(ceil(scroll.contentSize.height / lineHeight)))
        if lastReportedLine != first {
            lastReportedLine = first
            onLineChanged(first)
        }
        if !force, renderedRange.contains(first), renderedRange.upperBound >= min(totalLines + 1, first + UInt64(count)) { return }
        // Begin with the actual visible line; preceding overscan must never spend
        // the bounded scan budget before visible content is loaded.
        let top = first
        if !force && requestedTop == top { return }
        requestedTop = top
        loadTask?.cancel()
        let file = file
        let snapshot = index
        loadTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                var rows: [MappedLogRow] = []
                var next = top
                var estimated = false
                // Each pass keeps its byte budget. Continue from the next logical
                // row so a tall window can display more than one budget of prefixes.
                while rows.count < count + 32 {
                    try Task.checkCancellation()
                    if let snapshot, snapshot.isComplete, next > snapshot.lineCount { break }
                    let batch = try file.viewport(firstLine: next, count: count + 32 - rows.count, index: snapshot)
                    estimated = estimated || batch.isEstimated
                    guard !batch.rows.isEmpty else { break }
                    rows.append(contentsOf: batch.rows)
                    guard let last = batch.rows.last, last.line >= next else { break }
                    next = last.line + 1
                    // Before indexing catches up, a truncated row may have no known
                    // end boundary. Wait for the next index publication to resume.
                    if batch.isEstimated || snapshot == nil { break }
                }
                return MappedLogViewport(rows: rows, isEstimated: estimated)
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard let self else { return }
                self.rows = result.rows
                self.setAccessibilityValue(result.rows.map(\.text).joined(separator: "\n"))
                self.renderedRange = top..<(top + UInt64(result.rows.count))
                self.selectedRows = nil
                self.selectionAnchor = nil
                let maxCharacters = result.rows.map { $0.text.utf16.count }.max() ?? 0
                let width = max(self.scroll?.contentSize.width ?? 0, CGFloat(maxCharacters) * self.fontSize * 0.64 + 125)
                self.setFrameSize(NSSize(width: width, height: self.frame.height))
                if result.rows.contains(where: \.isTruncated) {
                    self.onStatus("超长行仅显示前 4096 UTF-8 字节，复制限于已显示内容。")
                } else if result.rows.isEmpty && result.isEstimated {
                    self.onStatus("当前位置处于尚未索引的长行内，索引完成后可准确定位。")
                }
                self.needsDisplay = true
            } catch is CancellationError { }
            catch { self?.onStatus(error.localizedDescription) }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        (theme?.background ?? NSColor.textBackgroundColor).setFill()
        dirtyRect.fill()
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme?.foreground ?? NSColor.textColor]
        let numberAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme?.secondary ?? NSColor.secondaryLabelColor]
        let gutterX = visibleRect.minX
        for (index, row) in rows.enumerated() {
            let y = CGFloat(row.line - 1) * lineHeight
            guard y + lineHeight >= dirtyRect.minY, y <= dirtyRect.maxY else { continue }
            if selectedRows?.contains(index) == true {
                (theme?.selection ?? NSColor.selectedTextBackgroundColor).withAlphaComponent(0.45).setFill()
                NSRect(x: visibleRect.minX, y: y, width: visibleRect.width, height: lineHeight).fill()
            }
            let text = row.text.replacingOccurrences(of: "\t", with: "    ") + (row.isTruncated ? " …" : "")
            (text as NSString).draw(at: NSPoint(x: 110, y: y + 2), withAttributes: attrs)
            (theme?.background ?? NSColor.windowBackgroundColor).setFill()
            NSRect(x: gutterX, y: y, width: 100, height: lineHeight).fill()
            (String(row.line) as NSString).draw(at: NSPoint(x: gutterX + 8, y: y + 2), withAttributes: numberAttrs)
        }
    }

    override func magnify(with event: NSEvent) {
        let top = UInt64(max(0, floor(visibleRect.minY / lineHeight))) + 1
        fontSize = min(32, max(8, fontSize * (1 + event.magnification)))
        resizeDocument()
        go(to: top)
    }

    private func rowIndex(for event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        let number = UInt64(max(0, floor(point.y / lineHeight))) + 1
        return rows.firstIndex(where: { $0.line == number })
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectionAnchor = rowIndex(for: event)
        selectedRows = selectionAnchor.map { $0...$0 }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if let anchor = selectionAnchor, let end = rowIndex(for: event) {
            selectedRows = min(anchor, end)...max(anchor, end)
            needsDisplay = true
        }
    }

    @objc func copy(_ sender: Any?) {
        guard let selectedRows else { return }
        let text = selectedRows.compactMap { rows.indices.contains($0) ? rows[$0].text : nil }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        onStatus("已复制所选可见行。超长行复制显示前缀，换行统一为 LF。")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command), event.charactersIgnoringModifiers == "c" {
            copy(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard let scroll else { return }
        var origin = scroll.contentView.bounds.origin
        switch event.keyCode {
        case 125: origin.y += lineHeight
        case 126: origin.y -= lineHeight
        case 121: origin.y += scroll.contentSize.height
        case 116: origin.y -= scroll.contentSize.height
        case 115: origin.y = 0
        case 119: origin.y = frame.height - scroll.contentSize.height
        default: super.keyDown(with: event); return
        }
        scroll.contentView.scroll(to: NSPoint(x: origin.x, y: max(0, min(origin.y, frame.height - scroll.contentSize.height))))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}
