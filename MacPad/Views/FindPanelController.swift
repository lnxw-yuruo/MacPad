import AppKit
import SwiftUI

private final class FindPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) { close() }
}

@MainActor
final class FindPanelController: NSWindowController, NSWindowDelegate {
    private weak var state: AppState?
    private var layout = "current"
    init() { super.init(window: nil) }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    func present(state: AppState) {
        self.state = state
        if window == nil {
            let panel = FindPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 248),
                                  styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
            panel.title = L("查找、替换与计数")
            panel.isFloatingPanel = true
            panel.becomesKeyOnlyIfNeeded = false
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            let host = NSHostingView(rootView: FindReplaceView(state: state))
            host.sizingOptions = []
            panel.contentView = host
            panel.delegate = self
            panel.setFrameAutosaveName("MacPadFindPanel")
            panel.center()
            window = panel
        }
        window?.title = L("查找、替换与计数")
        updateLayout(scope: layout == "current" ? "current" : "directory", hasResults: layout == "results", resetSize: true)
        state.showFind = true
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in
            guard let panel = self?.window, panel.isVisible, let content = panel.contentView else { return }
            content.layoutSubtreeIfNeeded()
            func firstEditable(_ view: NSView) -> NSTextField? {
                if let field = view as? NSTextField, field.isEditable { return field }
                return view.subviews.lazy.compactMap { firstEditable($0) }.first
            }
            if let query = firstEditable(content) { panel.makeFirstResponder(query) }
        }
    }

    /// Scope changes resize downward while retaining the panel's top edge.
    func updateLayout(scope: String, hasResults: Bool, resetSize: Bool = false) {
        let next = scope == "directory" ? (hasResults ? "results" : "directory") : "current"
        let changed = next != layout
        layout = next
        guard let panel = window else { return }
        let height: CGFloat = next == "results" ? 540 : next == "directory" ? 370 : 248
        let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let chrome = panel.frame.height - panel.contentRect(forFrameRect: panel.frame).height
        panel.contentMinSize = NSSize(width: min(600, visible.width), height: min(height, visible.height - chrome))
        guard changed || resetSize else { return }
        let size = NSSize(width: resetSize ? min(640, visible.width) : min(max(600, panel.frame.width), visible.width),
                          height: min(height + chrome, visible.height))
        let frame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - size.height, width: size.width, height: size.height)
        panel.setFrame(WindowGeometry.fittedFrame(frame, in: visible), display: true)
    }

    func windowWillClose(_ notification: Notification) { state?.showFind = false }
}

@MainActor
extension AppState {
    func countCurrentMatches() {
        guard let document = active, !document.isLargeFile else { searchFeedback = L("大文件模式请使用大文件搜索。"); return }
        let text = document.text
        let options = search
        searchFeedback = L("正在计数…")
        runSearch(feedback: searchFeedback) { [self] request in
                let count = try await BackgroundWork.perform { try SearchService.count(in: text, options: options) }
                await searchDelivery()
                guard isCurrentSearch(request), document.text.utf8.elementsEqual(text.utf8), active?.id == document.id, search == options else { return }
                searchFeedback = LF("当前文档共 %ld 个匹配", count)
        }
    }

    func countAllOpenMatches() { searchOpenDocuments(replace: false) }
    func replaceAllOpenMatches() { searchOpenDocuments(replace: true) }

    private func searchOpenDocuments(replace: Bool) {
        if replace, !requireEditingPermission() { return }
        let snapshots = documents.filter { !$0.isLargeFile }.map { ($0.id, $0.text) }
        let options = search
        searchFeedback = replace ? L("正在准备替换预览…") : L("正在计数…")
        runSearch(feedback: searchFeedback) { [self] request in
                let prepared = try await BackgroundWork.perform {
                    try snapshots.map { item in
                        try Task.checkCancellation()
                        let edit = replace ? try WorkspaceSearchService.prepare(text: item.1, options: options) : WorkspaceTextReplacement(original: item.1, replacement: item.1, count: try SearchService.count(in: item.1, options: options))
                        return (id: item.0, edit: edit)
                    }
                }
                await searchDelivery()
                guard isCurrentSearch(request) else { return }
                guard search == options, prepared.allSatisfy({ item in documents.contains { $0.id == item.id && $0.text.utf8.elementsEqual(item.edit.original.utf8) } }) else {
                    searchFeedback = L("文档或查询已变化，请重新执行。"); return
                }
                let affected = prepared.filter { $0.edit.count > 0 }
                let count = affected.reduce(0) { $0 + $1.edit.count }
                searchFeedback = LF("全部标签共 %ld 个匹配，涉及 %ld 个文档", count, affected.count)
                guard replace, count > 0, showFind else { return }
                let alert = NSAlert()
                alert.messageText = LF("替换全部已打开标签中的 %ld 处匹配？", count)
                alert.informativeText = LF("将修改 %ld 个文档的编辑内容。各标签可单独撤销，修改后由你保存文件。", affected.count)
                alert.addButton(withTitle: L("取消"))
                alert.addButton(withTitle: L("替换"))
                guard alert.runModal() == .alertSecondButtonReturn, isCurrentSearch(request), search == options else { return }
                var changed = 0
                var skipped = 0
                for item in affected {
                    guard isCurrentSearch(request), requireEditingPermission() else { break }
                    guard let document = documents.first(where: { $0.id == item.id }), document.text.utf8.elementsEqual(item.edit.original.utf8), !document.isLargeFile else { skipped += 1; continue }
                    let editor = surface(for: document)
                    guard !editor.textView.hasMarkedText() else { skipped += 1; continue }
                    guard editor.replace(NSRange(location: 0, length: (document.text as NSString).length), with: item.edit.replacement) else { skipped += 1; continue }
                    changed += item.edit.count
                }
                searchFeedback = LF("已替换 %ld 处 · 跳过 %ld 个变化中或正在输入的文档", changed, skipped)
        }
    }

    func findAllOpen(backwards: Bool = false) {
        guard let current = active, !current.isLargeFile else { searchFeedback = L("大文件模式请使用大文件搜索。"); return }
        let snapshots = documents.filter { !$0.isLargeFile }.map { ($0.id, $0.text) }
        guard let index = snapshots.firstIndex(where: { $0.0 == current.id }) else { return }
        let options = search
        let selection = surface(for: current).textView.selectedRange()
        let from = searchStart(in: current, selection: selection, options: options, backwards: backwards)
        runSearch(feedback: searchFeedback) { [self] request in
                // Keep one candidate per document, independent of the number of matches.
                let results = try await BackgroundWork.perform {
                    try snapshots.enumerated().map { position, item in
                        try Task.checkCancellation()
                        let offset = position == index ? from : (backwards ? (item.1 as NSString).length + 1 : 0)
                        let scan = try SearchService.findAndCount(in: item.1, options: options, from: offset, backwards: backwards, collectMatches: true)
                        return (id: item.0, range: scan.range, count: scan.count, matches: scan.matches)
                    }
                }
                await searchDelivery()
                guard isCurrentSearch(request), showFind, active?.id == current.id, search == options, snapshots.allSatisfy({ item in documents.contains { $0.id == item.0 && $0.text.utf8.elementsEqual(item.1.utf8) && !$0.isLargeFile } }) else { return }
                searchFeedback = LF("全部标签共 %ld 个匹配", results.reduce(0) { $0 + $1.count })
                var order = backwards ? Array(stride(from: index - 1, through: 0, by: -1)) : Array((index + 1)..<results.count)
                let currentRange = results[index].range
                let currentIsDirect = currentRange.map { backwards ? $0.location < from : $0.location >= from } ?? false
                if currentIsDirect { order.insert(index, at: 0) }
                if options.wrapAround {
                    order += backwards ? Array(stride(from: results.count - 1, through: index + 1, by: -1)) : Array(0..<index)
                    if !currentIsDirect { order.append(index) }
                }
                for position in order {
                    guard let range = results[position].range,
                          let document = documents.first(where: { $0.id == results[position].id && !$0.isLargeFile }) else { continue }
                    let feedback = searchFeedback
                    selectedID = document.id
                    searchFeedback = feedback
                    selectSearchMatch(range, in: document, options: options, highlights: results[position].matches)
                    break
                }
        }
    }
}
