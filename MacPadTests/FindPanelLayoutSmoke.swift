import AppKit
import SwiftUI

@main struct FindPanelLayoutSmoke {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let state = AppState()
        state.findPanel.present(state: state)
        let panel = state.findPanel.window!
        settle(panel)
        precondition(panel.contentView!.bounds.height <= 300, "find panel must open compactly instead of restoring the oversized 460-point layout")
        precondition(panel.contentView!.bounds.width <= 680)
        precondition(queryField(panel)!.currentEditor() != nil, "presentation must focus the native query editor")
        panel.makeFirstResponder(nil)
        state.findPanel.present(state: state)
        settle(panel)
        precondition(queryField(panel)!.currentEditor() != nil, "re-presenting must focus query after another responder")
        panel.close()
        state.findPanel.present(state: state)
        settle(panel)
        precondition(queryField(panel)!.currentEditor() != nil, "reopening must focus the native query editor")
        let top = panel.frame.maxY
        state.findPanel.updateLayout(scope: "directory", hasResults: false)
        precondition(panel.contentView!.bounds.height == 370)
        precondition(abs(panel.frame.maxY - top) < 1, "expansion retains the top edge")
        state.findPanel.updateLayout(scope: "directory", hasResults: true)
        precondition(panel.contentView!.bounds.height == 540)
        state.findPanel.updateLayout(scope: "current", hasResults: false)
        precondition(panel.contentView!.bounds.height == 248)
        panel.setContentSize(NSSize(width: 680, height: 330))
        state.findPanel.updateLayout(scope: "current", hasResults: false)
        precondition(abs(panel.contentView!.bounds.height - 330) < 1, "feedback updates preserve user resizing")
        state.findPanel.present(state: state)
        precondition(panel.contentView!.bounds.height == 248, "presentation normalizes an oversized saved frame")

        let report = DirectorySearchReport(results: (1...8).map {
            DirectorySearchResult(url: URL(fileURLWithPath: "/workspace/sample-\($0).txt"), range: NSRange(location: 0, length: 6), line: $0,
                                  preview: "sample matching content · 第 \($0) 行")
        }, scannedFiles: 8)
        for language in ["zh-Hans", "en", "ja"] {
            state.settings.interfaceLanguage = language
            for theme in ["dark", "light"] {
                state.settings.appearance = theme
                for (scope, results) in [("current", false), ("open", false), ("directory", false), ("directory", true)] {
                    let host = NSHostingView(rootView: FindReplaceView(state: state, scope: scope, directoryResults: results ? report : nil))
                    host.sizingOptions = []
                    panel.contentView = host
                    state.findPanel.updateLayout(scope: scope, hasResults: results, resetSize: true)
                    state.search.query = "sample"
                    state.searchFeedback = results ? "8 matches · 8 files" : ""
                    settle(panel)
                    let name = "\(language)-\(theme)-\(scope)\(results ? "-results" : "")"
                    try checkAndSnapshot(panel, name: name)
                    panel.setContentSize(NSSize(width: 600, height: panel.contentView!.bounds.height))
                    settle(panel)
                    try checkAndSnapshot(panel, name: name + "-narrow")
                }
            }
        }
        panel.cancelOperation(nil)
        precondition(!panel.isVisible && !state.showFind, "Escape closes the panel and resets visibility state")
        precondition(state.prepareTermination())
        print("PASS native find panel sizes, scope expansion, user resizing, Escape, control bounds and dark/light snapshots in Chinese, English and Japanese")
    }

    @MainActor static func queryField(_ panel: NSWindow) -> NSTextField? {
        func firstEditable(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap { firstEditable($0) }.first
        }
        return panel.contentView.flatMap { firstEditable($0) }
    }

    @MainActor static func settle(_ panel: NSWindow) {
        let deadline = Date().addingTimeInterval(0.12)
        while Date() < deadline {
            panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    @MainActor static func checkAndSnapshot(_ panel: NSWindow, name: String) throws {
        let host = panel.contentView!
        func controls(_ view: NSView) -> [NSControl] {
            (view as? NSControl).map { [$0] } ?? view.subviews.flatMap { controls($0) }
        }
        let nativeControls = controls(host)
        let fields = nativeControls.compactMap { $0 as? NSTextField }
        precondition(fields.count >= 2, "both native input fields exist in \(name)")
        for control in nativeControls where control is NSButton || control is NSTextField || control is NSSegmentedControl {
            let frame = control.convert(control.bounds, to: host)
            precondition(host.bounds.insetBy(dx: -2, dy: -2).contains(frame), "control \(control) must fit in \(name): \(frame) within \(host.bounds)")
        }
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/find-panel-\(name).png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        print("Find layout \(name) \(host.bounds.size), \(fields.count) fields")
    }
}
