import AppKit
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static weak var current: AppDelegate?
    weak var state: AppState?
    weak var updates: DirectUpdateManager?
    private weak var mainWindow: NSWindow?
    var reopenMainWindow: (() -> Void)?
    private var pendingFileURLs: [URL] = []
    private var terminationRequested = false
    private var pendingWindowCloses = Set<Int>()
    private var approvedWindowCloses = Set<Int>()
    private var closeDecision: (UUID, Task<Bool, Never>)?
    override init() { super.init(); Self.current = self }
    func applicationDidFinishLaunching(_ notification: Notification) {
        installOpenDocumentsHandler()
        Self.current = self
        MenuLocalization.shared.start()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowDidChangeScreen(_ notification: Notification) {
        if let window = notification.object as? NSWindow { WindowGeometry.fit(window) }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        DispatchQueue.main.async { WindowGeometry.fit(window) }
    }
    func applicationDidChangeScreenParameters(_ notification: Notification) {
        for window in NSApp.windows { WindowGeometry.fit(window) }
    }
    func installOpenDocumentsHandler() {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(receiveOpenDocuments(_:reply:)),
                                                    forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenDocuments))
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        queueFiles(urls)
    }

    @objc private func receiveOpenDocuments(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        // Consume the whole Finder request before SwiftUI routes it as a scene-opening event.
        guard let items = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)), items.numberOfItems > 0 else { return }
        queueFiles((1...items.numberOfItems).compactMap { items.atIndex($0)?.fileURLValue })
    }

    private func queueFiles(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        pendingFileURLs += files
        if let mainWindow {
            if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            reopenMainWindow?()
        }
        openPendingFiles()
    }

    func openPendingFiles() {
        guard let state else { return }
        let urls = pendingFileURLs
        pendingFileURLs.removeAll()
        for url in urls { state.openFromUser(url) }
    }

    func claimMainWindow(_ window: NSWindow) -> Bool {
        // All tabs share one set of native editors. A second scene must not mount them.
        if let mainWindow, mainWindow !== window {
            window.orderOut(nil)
            window.close()
            if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
            mainWindow.makeKeyAndOrderFront(nil)
            return false
        }
        mainWindow = window
        return true
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === mainWindow { mainWindow = nil }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationRequested else { return .terminateLater }
        terminationRequested = true
        updates?.terminationBegan()
        state?.beginSessionClose()
        Task { [weak self, weak sender] in
            guard let self, let sender else { return }
            let approved = await sessionCloseDecision()
            if !approved {
                terminationRequested = false
                state?.endSessionClose()
                updates?.terminationCancelled()
            }
            sender.reply(toApplicationShouldTerminate: approved)
        }
        return .terminateLater
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        let number = sender.windowNumber
        if approvedWindowCloses.remove(number) != nil { return true }
        guard let state else { return true }
        if let event = NSApp.currentEvent, event.type == .keyDown,
           event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" {
            if let active = state.active { state.close(active) }
            return false
        }
        guard pendingWindowCloses.insert(number).inserted else { return false }
        state.beginSessionClose()
        Task { [weak self, weak sender] in
            guard let self, let sender else { return }
            let approved = await sessionCloseDecision()
            pendingWindowCloses.remove(number)
            if approved {
                approvedWindowCloses.insert(number)
                sender.performClose(nil)
            }
            state.endSessionClose()
        }
        return false
    }
    private func sessionCloseDecision() async -> Bool {
        if let existing = closeDecision { return await existing.1.value }
        let id = UUID()
        let work = Task { await confirmSessionClose() }
        closeDecision = (id, work)
        let approved = await work.value
        if closeDecision?.0 == id { closeDecision = nil }
        return approved
    }
    private func confirmSessionClose() async -> Bool {
        guard let state else { return true }
        if await state.prepareTerminationAsync() { return true }
        let alert = NSAlert()
        alert.messageText = L("会话备份未能写入")
        alert.informativeText = L("可先导出当前所有草稿再退出。直接退出会丢失尚未持久化的修改。")
        alert.addButton(withTitle: L("取消"))
        alert.addButton(withTitle: L("导出草稿后退出…"))
        alert.addButton(withTitle: L("仍然退出"))
        switch alert.runModal() {
        case .alertSecondButtonReturn: return await state.exportSessionForExitAsync()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
}
