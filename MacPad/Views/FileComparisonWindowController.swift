import AppKit
import SwiftUI
import Combine

@MainActor
final class FileComparisonWindowController: NSObject, NSWindowDelegate {
    static let shared = FileComparisonWindowController()
    private(set) var window: NSWindow?
    private var model: FileComparisonModel?
    private var languageObservation: AnyCancellable?

    func present(state: AppState, settings: EditorSettings) {
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = FileComparisonModel(state: state, settings: settings)
        self.model = model
        let host = NSHostingView(rootView: FileComparisonView(model: model))
        host.sizingOptions = []
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: WindowGeometry.initialContentSize(in: visible)),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.contentMinSize = WindowGeometry.minimumContentSize(in: visible)
        window.title = L("文件对比")
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        languageObservation = settings.$interfaceLanguage.sink { [weak window] _ in
            DispatchQueue.main.async { window?.title = L("文件对比") }
        }
        window.center()
        WindowGeometry.fit(window)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func undo(_ sender: Any?) { model?.activeUndoManager?.undo() }
    @objc func redo(_ sender: Any?) { model?.activeUndoManager?.redo() }
    func windowWillClose(_ notification: Notification) {
        model?.stop()
        languageObservation = nil
        (notification.object as? NSWindow)?.contentView = nil
        model = nil
        window = nil
    }
    func windowDidChangeScreen(_ notification: Notification) { if let window { WindowGeometry.fit(window) } }
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model?.activeUndoManager }
}
