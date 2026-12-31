import AppKit
import SwiftUI

@main struct RegionLayoutSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let base = MacPadEnvironment.testRoot!
        let folder = base.appendingPathComponent("colors")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: folder.appendingPathComponent("sample.txt"))
        let state = AppState()
        state.workspace.open(folder)
        await state.workspace.waitForLoads()
        let document = state.active!
        document.text = "first line\nsecond line\n"
        document.selection = NSRange(location: 1, length: 3)
        let host = NSHostingView(rootView: MainWindowView(state: state, settings: state.settings))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        func settle() {
            let end = Date().addingTimeInterval(0.2)
            while Date() < end {
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
        }
        func outlines(_ view: NSView) -> [NSOutlineView] {
            (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlines)
        }
        settle()
        let surface = state.surface(for: document)
        let originalSelection = surface.textView.selectedRange()
        state.settings.applyThemePreset(.mixed)
        settle()
        let outline = outlines(host).first!
        precondition(RegionPalette.hex(outline.backgroundColor) == "#FFFFFF", "sidebar has its independent white background")
        precondition(RegionPalette.hex(surface.textView.backgroundColor) == "#1E1E1E", "editor remains dark alongside the white sidebar")
        precondition(outline.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
        precondition(surface.textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        state.settings.theme.editor.backgroundHex = "#DDF4EE"
        state.settings.theme.chrome.backgroundHex = "#E7EEFC"
        settle()
        precondition(RegionPalette.hex(surface.textView.backgroundColor) == "#DDF4EE", "custom editor color updates live")
        precondition(document.text == "first line\nsecond line\n" && surface.textView.selectedRange() == originalSelection, "live appearance preserves content and selection")
        precondition(!surface.textView.undoManager!.canUndo, "appearance changes create no undo entries")
        let customSettings = state.settings.theme
        for mode in ["dark", "light", "system", "dark", "light"] {
            state.settings.appearance = mode
            settle()
            precondition(state.settings.theme == customSettings, "default appearance does not mutate independent region settings")
            precondition(RegionPalette.hex(outlines(host).first!.backgroundColor) == "#FFFFFF", "custom sidebar stays white after default appearance changes")
            precondition(RegionPalette.hex(surface.textView.backgroundColor) == "#DDF4EE", "custom editor background stays mint after default appearance changes")
            precondition(RegionPalette.hex(state.settings.palette(for: .chrome, fallback: NSApp.effectiveAppearance).background) == "#E7EEFC")
            precondition(document.text == "first line\nsecond line\n" && surface.textView.selectedRange() == originalSelection)
            precondition(!surface.textView.undoManager!.canUndo)
        }
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        for language in ["zh-Hans", "en", "ja"] {
            state.settings.interfaceLanguage = language
            let settingsHost = NSHostingView(rootView: SettingsView(settings: state.settings))
            let settingsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 650), styleMask: [.titled], backing: .buffered, defer: false)
            settingsWindow.contentView = settingsHost
            settingsHost.layoutSubtreeIfNeeded()
            settle()
            let colors = fields(settingsHost).filter { ["#FFFFFF", "#E7EEFC", "#DDF4EE"].contains($0.stringValue) }
            precondition(colors.count == 3, "settings renders the three independent HEX values")
            precondition(colors.allSatisfy { $0.bounds.width >= 90 }, "HEX inputs have room to display all seven characters")
            precondition(colors.allSatisfy { $0.convert($0.bounds, to: settingsHost).minX < 300 }, "region controls retain the full settings width in each language")
        }
        let originalAppearance = NSApp.appearance
        defer { NSApp.appearance = originalAppearance }
        state.settings.appearance = "system"
        state.settings.theme = AppTheme(editor: RegionTheme(mode: "dark"))
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: name)
            settle()
            let currentOutline = outlines(host).first!
            precondition(currentOutline.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == name, "inherited sidebar follows application appearance live")
            precondition(surface.textView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, "independently dark editor remains dark")
        }
        precondition(state.prepareTermination())
        print("PASS independent sidebar/chrome/editor native colors, live updates, selection/undo protection and settings HEX entry")
    }
}
