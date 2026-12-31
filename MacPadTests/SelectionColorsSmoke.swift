import AppKit
import SwiftUI
import Combine

@main struct SelectionColorsSmoke {
    @MainActor static func main() throws {
        let suite = "local.macpad.selection-colors.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: defaults)
        if CommandLine.arguments.contains("--ui") {
            showSample(settings)
            return
        }
        let light = NSAppearance(named: .aqua)!, dark = NSAppearance(named: .darkAqua)!
        for (background, expected) in [("#FFFFFF", "#B7E4C7"), ("#DDF4EE", "#B7E4C7"), ("#151515", "#28583D")] {
            settings.theme.editor.backgroundHex = background
            let palette = settings.palette(for: .editor, fallback: light)
            precondition(RegionPalette.hex(palette.matchingBackground) == expected)
            precondition(palette.matchingBackground.alphaComponent == 1)
            precondition(RegionPalette.contrast(palette.selection, palette.selectionForeground) >= 4.5)
        }
        let sidebar = settings.palette(for: .sidebar, fallback: light).paletteSignature
        let chrome = settings.palette(for: .chrome, fallback: light).paletteSignature
        let old = settings.palette(for: .editor, fallback: light).paletteSignature
        var custom = TextHighlightTheme()
        custom.setHex("ffee88", for: .selection)
        custom.setHex("#DDAAFF", for: .matching)
        settings.textHighlightTheme = custom
        precondition(custom.selectionHex == "#FFEE88")
        precondition(settings.palette(for: .editor, fallback: light).paletteSignature != old)
        precondition(settings.palette(for: .sidebar, fallback: light).paletteSignature == sidebar)
        precondition(settings.palette(for: .chrome, fallback: light).paletteSignature == chrome)
        precondition(EditorSettings(defaults: defaults).textHighlightTheme == custom)
        settings.reload()
        precondition(settings.textHighlightTheme == custom)
        for preset in ThemePreset.allCases {
            settings.applyThemePreset(preset)
            for appearance in ["light", "dark", "system"] {
                settings.appearance = appearance
                for fallback in [light, dark] {
                    let palette = settings.palette(for: .editor, fallback: fallback)
                    precondition(RegionPalette.hex(palette.selection) == "#FFEE88")
                    precondition(RegionPalette.hex(palette.matchingBackground) == "#DDAAFF")
                    precondition(RegionPalette.contrast(palette.selection, palette.selectionForeground) >= 4.5)
                }
            }
        }
        let savedRegion = settings.theme
        let savedDiff = settings.comparisonDifferenceTheme
        settings.textHighlightTheme.setHex(nil, for: .selection)
        precondition(settings.textHighlightTheme.matchingHex == "#DDAAFF")
        settings.textHighlightTheme = TextHighlightTheme()
        precondition(settings.theme == savedRegion && settings.comparisonDifferenceTheme == savedDiff)
        defaults.set(Data(##"{"selectionHex":"invalid","matchingHex":"#ABCDEF"}"##.utf8), forKey: "textHighlightTheme")
        settings.reload()
        let palette = settings.palette(for: .editor, fallback: light)
        precondition(RegionPalette.hex(palette.matchingBackground) == "#ABCDEF")
        precondition(RegionPalette.hex(palette.selection) == RegionPalette.hex(SyntaxTheme.selectionColor(appearance: palette.appearance)))
        verifyEffectiveAppearanceHex(settings)
        print("PASS independent defaults, readable selection, cache signatures, persistence/reload, presets, scoped resets and invalid saved HEX fallback")
    }
    @MainActor private static func verifyEffectiveAppearanceHex(_ settings: EditorSettings) {
        let app = NSApplication.shared
        let originalAppearance = app.appearance
        defer { app.appearance = originalAppearance }
        settings.appearance = "system"
        settings.theme = AppTheme()
        settings.textHighlightTheme = TextHighlightTheme()
        app.appearance = NSAppearance(named: .aqua)
        let host = NSHostingView(rootView: TextHighlightColorSettingsView(settings: settings))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 250), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        func settle() {
            let end = Date().addingTimeInterval(0.2)
            while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        }
        func fields(_ view: NSView) -> [NSTextField] {
            (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
        }
        settle()
        for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
            app.appearance = NSAppearance(named: name)
            settle()
            let palette = settings.palette(for: .editor, fallback: app.effectiveAppearance)
            let values = fields(host).filter(\.isEditable).map(\.stringValue)
            precondition(values.contains(RegionPalette.hex(palette.selection)), "Selection HEX follows effective system appearance")
            precondition(values.contains(RegionPalette.hex(palette.matchingBackground)), "Occurrence HEX follows effective system appearance")
            precondition(settings.appearance == "system" && settings.theme == AppTheme() && settings.textHighlightTheme == TextHighlightTheme(), "System appearance synchronizes display without saving custom values")
        }
    }

    @MainActor private static func showSample(_ settings: EditorSettings) {
        precondition(MacPadEnvironment.testRoot != nil, "--ui requires MACPAD_TEST_ROOT for isolated localization preferences")
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        settings.appearance = "light"
        settings.theme.editor.backgroundHex = "#FFFFFF"
        settings.interfaceLanguage = CommandLine.arguments.contains("--ja") ? "ja" : CommandLine.arguments.contains("--en") ? "en" : "zh-Hans"
        MacPadEnvironment.defaults.set(settings.interfaceLanguage, forKey: "interfaceLanguage")
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 450))
        text.string = "let value = 1\nlet other = value\nprint(value)\n\nSelect value to see every matching occurrence.\n"
        text.font = .monospacedSystemFont(ofSize: 22, weight: .regular)
        text.usesFontPanel = false
        text.allowsUndo = true
        let engine = SelectionHighlightEngine()
        func refresh() {
            let palette = settings.palette(for: .editor, fallback: app.effectiveAppearance)
            text.regionPalette = palette
            text.backgroundColor = palette.background
            text.textColor = palette.foreground
            text.selectedTextAttributes = [.backgroundColor: palette.selection, .foregroundColor: palette.selectionForeground]
            engine.highlight(text)
        }
        let window = NSWindow(contentRect: NSRect(x: 40, y: 70, width: 1200, height: 720), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "MacPad — Isolated Color Settings and Synthetic Editor"
        window.isReleasedWhenClosed = false
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 720))
        let host = NSHostingView(rootView: SettingsView(settings: settings))
        host.frame = NSRect(x: 0, y: 0, width: 480, height: 720)
        text.frame = NSRect(x: 480, y: 0, width: 720, height: 720)
        container.addSubview(host)
        container.addSubview(text)
        window.contentView = container
        let observation = settings.objectWillChange.sink {
            DispatchQueue.main.async { refresh() }
        }
        let selection = NotificationCenter.default.addObserver(forName: NSTextView.didChangeSelectionNotification, object: text, queue: .main) { _ in
            MainActor.assumeIsolated { engine.highlight(text) }
        }
        text.setSelectedRange(NSRange(location: 4, length: 5))
        refresh()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(text)
        app.activate(ignoringOtherApps: true)
        withExtendedLifetime(observation) { app.run() }
        NotificationCenter.default.removeObserver(selection)
    }

}
