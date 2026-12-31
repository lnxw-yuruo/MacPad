import AppKit
import SwiftUI

/// Public AppKit settings presentation for macOS 13. Keep the host alive on close
/// so opening settings again preserves unapplied shortcut drafts.
@MainActor
final class SettingsWindowController: ObservableObject {
    private var controller: NSWindowController?

    func show(settings: EditorSettings, updates: DirectUpdateManager) {
        if controller == nil {
            let host = NSHostingController(rootView: NativeSettingsContent(settings: settings, updates: updates))
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.title = LF("%@ 设置", "MacPad")
            window.center()
            controller = NSWindowController(window: window)
        }
        controller?.showWindow(nil)
        controller?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct NativeSettingsContent: View {
    @ObservedObject var settings: EditorSettings
    @ObservedObject var updates: DirectUpdateManager
    @AppStorage("interfaceLanguage", store: MacPadEnvironment.defaults) private var language = "system"
    var body: some View {
        SettingsView(settings: settings, updates: updates)
            .background(SettingsWindowTitle(language: language))
            .environment(\.locale, Locale(identifier: interfaceLanguageIdentifier(language)))
    }
}


/// Updates the native title without replacing the settings view or its draft state.
struct SettingsWindowTitle: NSViewRepresentable {
    let language: String
    func makeNSView(context: Context) -> TitleView { TitleView() }
    func updateNSView(_ view: TitleView, context: Context) {
        view.updateTitle()
    }
    final class TitleView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTitle()
        }
        func updateTitle() { window?.title = LF("%@ 设置", "MacPad") }
    }
}
