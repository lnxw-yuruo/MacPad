import SwiftUI
import AppKit

@main
struct MacPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()
    @StateObject private var settingsWindow = SettingsWindowController()
    @StateObject private var updates = DirectUpdateManager()
    @Environment(\.openWindow) private var openWindow
    @AppStorage("interfaceLanguage", store: MacPadEnvironment.defaults) private var interfaceLanguage = "system"
    private var initialSize: NSSize {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return .zero }
        return WindowGeometry.initialContentSize(in: screen.visibleFrame)
    }
    var body: some Scene {
        editorWindow
        Settings {
            SettingsView(settings: state.settings, updates: updates)
                .background(SettingsWindowTitle(language: interfaceLanguage))
                .environment(\.locale, Locale(identifier: interfaceLanguageIdentifier(interfaceLanguage)))
        }
        .commands {
            CommandGroup(after: .appInfo) {
                if updates.available {
                    Button(L("检查更新…")) { updates.checkForUpdates() }
                        .disabled(!updates.canCheckForUpdates)
                }
            }
            CommandGroup(replacing: .appSettings) {
                if #available(macOS 14, *) {
                    SettingsLink { Label(L("设置…"), systemImage: "gearshape") }.keyboardShortcut(FixedCommandShortcut.settings.shortcut)
                } else {
                    Button(L("设置…")) {
                        settingsWindow.show(settings: state.settings, updates: updates)
                    }.keyboardShortcut(FixedCommandShortcut.settings.shortcut)
                }
                Divider()
                Button(L("隐私与恢复数据…")) { state.showPrivacy = true }
            }
        }
        .environment(\.locale, Locale(identifier: interfaceLanguageIdentifier(interfaceLanguage)))
    }

    private var editorWindow: some Scene {
        WindowGroup("MacPad", id: "main") {
            MainEditorScene(state: state, settings: state.settings, onMounted: { updates.startOnce(state: state) })
                .environment(\.locale, Locale(identifier: interfaceLanguageIdentifier(interfaceLanguage)))
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    state.openFromUser(url)
                }
                .onAppear {
                    delegate.state = state
                    delegate.updates = updates
                    let action = openWindow
                    delegate.reopenMainWindow = { action(id: "main") }
                    delegate.installOpenDocumentsHandler()
                    state.settings.applyAppearance()
                    delegate.openPendingFiles()
                }
        }
        .defaultSize(width: initialSize.width, height: initialSize.height)
        .commands { AppCommands(state: state, settings: state.settings) }
        .environment(\.locale, Locale(identifier: interfaceLanguageIdentifier(interfaceLanguage)))
    }
}

struct MainEditorScene: View {
    @ObservedObject var state: AppState
    @ObservedObject var settings: EditorSettings
    var onMounted: () -> Void = {}
    @State private var ownsWindow = false

    var body: some View {
        Group {
            if ownsWindow {
                MainWindowView(state: state, settings: settings)
                    .onAppear(perform: onMounted)
            } else {
                Color.clear
            }
        }
        .background(WindowAccessor(state: state) { ownsWindow = true })
    }
}

