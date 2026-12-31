import AppKit
import Combine

@main struct RegionThemeSmoke {
    @MainActor static func main() throws {
        let dark = NSAppearance(named: .darkAqua)!
        let light = NSAppearance(named: .aqua)!
        let suite = "MacPad.RegionThemeSmoke.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = EditorSettings(defaults: defaults)
        precondition(settings.theme == AppTheme())
        precondition(RegionPalette.color(hex: "#abcdef") != nil)
        precondition(RegionPalette.color(hex: "#12345678") == nil)
        precondition(RegionPalette.color(hex: "oops") == nil)
        precondition(RegionPalette.hex(RegionPalette.color(hex: "abcdef")!) == "#ABCDEF")
        let wideColors = [NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1),
                          NSColor(colorSpace: .extendedSRGB, components: [1.5, -0.3, 0.5, 1], count: 4)]
        for color in wideColors {
            let serialized = RegionPalette.hex(color)
            precondition(RegionPalette.color(hex: serialized) != nil, "wide gamut colors must serialize to six hex digits: \(serialized)")
            precondition(serialized == serialized.uppercased())
        }
        for appearance in [dark, light] {
            let palette = settings.palette(for: .editor, fallback: appearance)
            precondition(palette.background == SyntaxTheme.backgroundColor(appearance: appearance))
            for role in SyntaxRole.allCases {
                precondition(palette.syntaxColor(for: role) == SyntaxTheme.color(for: role, appearance: appearance))
            }
        }
        settings.applyThemePreset(.mixed)
        precondition(settings.palette(for: .sidebar, fallback: dark).background == RegionPalette.color(hex: "#FFFFFF"))
        precondition(settings.palette(for: .editor, fallback: light).appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        settings.theme.editor.backgroundHex = "#88AA99"
        let custom = settings.palette(for: .editor, fallback: dark)
        precondition(custom.appearance.bestMatch(from: [.darkAqua, .aqua]) == .aqua)
        precondition(custom.paletteSignature != settings.palette(for: .sidebar, fallback: dark).paletteSignature)
        for role in SyntaxRole.allCases {
            precondition(RegionPalette.contrast(custom.syntaxColor(for: role), custom.background) >= 4.5)
        }
        let cachedColor = custom.syntaxColor(for: .comment)
        precondition(custom.syntaxColor(for: .comment) === cachedColor, "palette must reuse precomputed syntax colors")
        let cachedPalette = settings.palette(for: .editor, fallback: dark)
        precondition(cachedPalette.syntaxColor(for: .comment) === custom.syntaxColor(for: .comment), "settings must reuse the region palette")
        settings.theme.editor.backgroundHex = "#99AABB"
        let changedPalette = settings.palette(for: .editor, fallback: dark)
        precondition(changedPalette.paletteSignature != custom.paletteSignature)
        precondition(changedPalette.syntaxColor(for: .comment) !== cachedColor)
        for region in AppearanceRegion.allCases { _ = settings.palette(for: region, fallback: light) }
        let stable = settings.palette(for: .editor, fallback: light)
        precondition(stable.syntaxColor(for: .comment) === settings.palette(for: .editor, fallback: light).syntaxColor(for: .comment))
        precondition(EditorSettings(defaults: defaults).theme == settings.theme)
        // Global defaults never overwrite explicitly configured regional colors or their palette.
        let customTheme = AppTheme(sidebar: RegionTheme(mode: "inherit", backgroundHex: "#DDF4EE"),
                                   chrome: RegionTheme(mode: "light", backgroundHex: "#123456"),
                                   editor: RegionTheme(mode: "dark", backgroundHex: "#FFFFFF"))
        settings.theme = customTheme
        let storedTheme = defaults.data(forKey: "regionTheme")
        let signatures = Dictionary(uniqueKeysWithValues: AppearanceRegion.allCases.map { ($0, settings.palette(for: $0, fallback: light).paletteSignature) })
        for mode in ["light", "dark", "system", "dark", "light"] {
            settings.appearance = mode
            precondition(settings.theme == customTheme && defaults.data(forKey: "regionTheme") == storedTheme, "global appearance must not rewrite a user's custom regional settings")
            for fallback in [light, dark] {
                for region in AppearanceRegion.allCases {
                    precondition(settings.palette(for: region, fallback: fallback).paletteSignature == signatures[region], "custom regional palette remains stable across global and system changes")
                }
            }
            let restored = EditorSettings(defaults: defaults)
            precondition(restored.theme == customTheme && restored.appearance == mode, "persisted custom colors survive settings reload after global changes")
        let comparisonTheme = ComparisonDifferenceTheme(removedRowHex: "#FFD6D9", insertedRowHex: "#C8F0D4",
                                                         removedInlineHex: "#E85D68", insertedInlineHex: "#3FAE68")
        settings.comparisonDifferenceTheme = comparisonTheme
        precondition(EditorSettings(defaults: defaults).comparisonDifferenceTheme == comparisonTheme,
                     "custom comparison colors survive settings reload")
        }
        settings.appearance = "system"
        settings.applyThemePreset(.defaults)
        precondition(settings.theme == AppTheme())
        let document = EditorDocument(text: "let value = 1\nlet value = 2\n")
        let surface = EditorSurface(document: document, settings: settings)
        surface.replace(NSRange(location: 0, length: 0), with: "// edit\n")
        surface.textView.selectedRanges = [NSValue(range: NSRange(location: 11, length: 5)), NSValue(range: NSRange(location: 25, length: 5))]
        let selections = surface.textView.selectedRanges
        let content = document.text
        let offset = surface.scrollView.contentView.bounds.origin
        settings.theme.editor.backgroundHex = "#123456"
        surface.apply(settings)
        precondition(surface.textView.backgroundColor == RegionPalette.color(hex: "#123456"))
        precondition(surface.textView.selectedRanges == selections)
        precondition(document.text == content)
        precondition(surface.scrollView.contentView.bounds.origin == offset)
        surface.textView.undoManager?.undo()
        precondition(document.text == "let value = 1\nlet value = 2\n")
        surface.textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        let marked = surface.textView.markedRange()
        let attributes = surface.textView.textStorage!.attributedSubstring(from: marked)
        settings.theme.editor.backgroundHex = "#EEEEEE"
        surface.apply(settings)
        precondition(surface.textView.textStorage!.attributedSubstring(from: marked).isEqual(to: attributes))
        surface.textView.unmarkText()
        precondition(surface.textView.backgroundColor == RegionPalette.color(hex: "#EEEEEE"))
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 100))
        view.string = "word word"
        view.setSelectedRange(NSRange(location: 0, length: 4))
        let matches = SelectionHighlightEngine()
        view.regionPalette = RegionPalette(theme: RegionTheme(mode: "dark"), region: .editor, fallback: light)
        matches.highlight(view)
        let before = view.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: 5, effectiveRange: nil) as! NSColor
        view.regionPalette = RegionPalette(theme: RegionTheme(mode: "light"), region: .editor, fallback: light)
        matches.highlight(view)
        let after = view.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: 5, effectiveRange: nil) as! NSColor
        precondition(before != after, "selection cache must repaint identical query after palette change")
        view.string = "{\"key\": 1}"
        view.layoutManager!.ensureLayout(for: view.textContainer!)
        let syntax = SyntaxHighlightEngine()
        syntax.highlight(view, language: "JSON")
        func keyColor() -> NSColor? {
            view.layoutManager!.temporaryAttribute(.foregroundColor, atCharacterIndex: 3, effectiveRange: nil) as? NSColor
        }
        let deadline = Date().addingTimeInterval(10)
        while keyColor() == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(keyColor() == view.regionPalette!.syntaxColor(for: .jsonKey))
        let originalKeyColor = keyColor()
        view.regionPalette = RegionPalette(theme: RegionTheme(mode: "light", backgroundHex: "#888888"), region: .editor, fallback: light)
        syntax.viewportDidChange(view)
        precondition(keyColor() == view.regionPalette!.syntaxColor(for: .jsonKey))
        precondition(keyColor() != originalKeyColor, "syntax cache must include custom palette identity")
        // Settings created before NSApplication must attach when appearance is applied.
        let liveSettings = EditorSettings(defaults: UserDefaults(suiteName: suite + ".appearance")!)
        defer { UserDefaults(suiteName: suite + ".appearance")!.removePersistentDomain(forName: suite + ".appearance") }
        let application = NSApplication.shared
        liveSettings.applyAppearance()
        liveSettings.theme.sidebar.mode = "dark"
        application.appearance = light
        var appearanceChanges = 0
        let observation = liveSettings.objectWillChange.sink { appearanceChanges += 1 }
        application.appearance = dark
        precondition(appearanceChanges > 0, "main-thread appearance changes must publish before the hosted-view lifecycle continues")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let darkChanges = appearanceChanges
        precondition(darkChanges > 0, "application appearance must invalidate observed region views")
        let logDarkPalette = liveSettings.palette(for: .editor, fallback: application.effectiveAppearance)
        let explicitDarkPalette = liveSettings.palette(for: .sidebar, fallback: application.effectiveAppearance)
        application.appearance = light
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        precondition(appearanceChanges > darkChanges, "system appearance flips must publish a view refresh")
        let logLightPalette = liveSettings.palette(for: .editor, fallback: application.effectiveAppearance)
        precondition(logDarkPalette.paletteSignature != logLightPalette.paletteSignature, "virtual log palette must follow effective app appearance")
        precondition(liveSettings.palette(for: .sidebar, fallback: application.effectiveAppearance).paletteSignature == explicitDarkPalette.paletteSignature)
        withExtendedLifetime(observation) {}
        application.appearance = nil
        print("Region theme smoke passed")
    }
}
