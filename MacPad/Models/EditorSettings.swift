import AppKit
import Combine
import SwiftUI

enum MacPadEnvironment {
    static let testRoot: URL? = {
#if MACPAD_UPDATE_QA
        // Evaluate before any defaults or AppState storage lookup. No env override.
        let info = Bundle.main.infoDictionary ?? [:]
        guard UpdateConfiguration.updateQA(info: info) != nil,
              let root = UpdateConfiguration.updateQARoot(info: info) else {
            fatalError("Invalid isolated update QA identity, feed, key or data root")
        }
        return root
#else
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["MACPAD_TEST_ROOT"] ?? Bundle.main.object(forInfoDictionaryKey: "MacPadTestRoot") as? String { return URL(fileURLWithPath: path) }
        if environment["MACPAD_TEST_MODE"] == "1" {
            return FileManager.default.temporaryDirectory.appendingPathComponent("MacPad-XcodeTests-\(ProcessInfo.processInfo.processIdentifier)")
        }
        return nil
#endif
    }()
    static var defaults: UserDefaults {
        guard let root = testRoot else { return .standard }
        return UserDefaults(suiteName: "local.macpad.tests." + root.lastPathComponent)!
    }
}

final class EditorSettings: ObservableObject {
    @Published var interfaceLanguage: String { didSet { defaults.set(interfaceLanguage, forKey: "interfaceLanguage"); NotificationCenter.default.post(name: Notification.Name("MacPadInterfaceLanguageChanged"), object: nil) } }
    @Published var theme: AppTheme { didSet { if let data = try? JSONEncoder().encode(theme) { defaults.set(data, forKey: "regionTheme") } } }
    @Published var comparisonDifferenceTheme: ComparisonDifferenceTheme {
        didSet { if let data = try? JSONEncoder().encode(comparisonDifferenceTheme) { defaults.set(data, forKey: "comparisonDifferenceTheme") } }
    }
    @Published var textHighlightTheme: TextHighlightTheme {
        didSet { if let data = try? JSONEncoder().encode(textHighlightTheme) { defaults.set(data, forKey: "textHighlightTheme") } }
    }
    @Published var defaultEncoding: String { didSet { defaults.set(defaultEncoding, forKey: "defaultEncoding") } }
    @Published var defaultEnding: String { didSet { defaults.set(defaultEnding, forKey: "defaultEnding") } }
    @Published var recentLimit: Int { didSet { defaults.set(recentLimit, forKey: "recentLimit") } }
    @Published var snapshotInterval: Double { didSet { defaults.set(snapshotInterval, forKey: "snapshotInterval") } }
    @Published var externalChanges: Bool { didSet { defaults.set(externalChanges, forKey: "externalChanges") } }
    @Published var fontName: String { didSet { defaults.set(fontName, forKey: "fontName") } }
    @Published var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize") } }
    @Published var lineSpacing: Double { didSet { defaults.set(lineSpacing, forKey: "lineSpacing") } }
    @Published var tabWidth: Int { didSet { defaults.set(tabWidth, forKey: "tabWidth") } }
    @Published var spaces: Bool { didSet { defaults.set(spaces, forKey: "spaces") } }
    @Published var autoIndent: Bool { didSet { defaults.set(autoIndent, forKey: "autoIndent") } }
    @Published var wrap: Bool { didSet { defaults.set(wrap, forKey: "wrap") } }
    @Published var lineNumbers: Bool { didSet { defaults.set(lineNumbers, forKey: "lineNumbers") } }
    @Published var invisibles: Bool { didSet { defaults.set(invisibles, forKey: "invisibles") } }
    @Published var currentLine: Bool { didSet { defaults.set(currentLine, forKey: "currentLine") } }
    @Published var appearance: String { didSet { defaults.set(appearance, forKey: "appearance"); applyAppearance() } }
    @Published var restoreSession: Bool { didSet { defaults.set(restoreSession, forKey: "restoreSession") } }
    @Published var toolbar: Bool { didSet { defaults.set(toolbar, forKey: "toolbar") } }
    @Published var shortcuts: [String: String] { didSet { defaults.set(shortcuts, forKey: "shortcuts") } }
    func shortcut(_ action: String) -> KeyboardShortcut? {
        ShortcutConfiguration.parse(shortcuts[action] ?? ShortcutConfiguration.definitions.first { $0.id == action }?.value ?? "")
    }
    private struct PaletteCacheEntry {
        let theme: RegionTheme
        let highlights: TextHighlightTheme
        let globalAppearance: String
        let fallbackName: NSAppearance.Name
        let palette: RegionPalette
    }
    private var appearanceObservation: NSKeyValueObservation?
    private var observedAppearanceName: NSAppearance.Name?
    private var paletteCache: [AppearanceRegion: PaletteCacheEntry] = [:]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = MacPadEnvironment.defaults) {
        self.defaults = defaults
        theme = defaults.data(forKey: "regionTheme").flatMap { try? JSONDecoder().decode(AppTheme.self, from: $0) } ?? AppTheme()
        comparisonDifferenceTheme = defaults.data(forKey: "comparisonDifferenceTheme").flatMap {
            try? JSONDecoder().decode(ComparisonDifferenceTheme.self, from: $0)
        } ?? ComparisonDifferenceTheme()
        textHighlightTheme = defaults.data(forKey: "textHighlightTheme").flatMap {
            try? JSONDecoder().decode(TextHighlightTheme.self, from: $0)
        } ?? TextHighlightTheme()
        shortcuts = defaults.dictionary(forKey: "shortcuts") as? [String: String] ?? [:]
        defaults.register(defaults: ["fontName": "Menlo", "fontSize": 13.0, "lineSpacing": 2.0,
            "tabWidth": 4, "spaces": true, "autoIndent": true, "wrap": true,
            "lineNumbers": true, "invisibles": false, "currentLine": true,
            "appearance": "system", "restoreSession": true, "toolbar": true])
        interfaceLanguage = defaults.string(forKey: "interfaceLanguage") ?? "system"
        defaultEncoding = defaults.string(forKey: "defaultEncoding") ?? "utf8"
        defaultEnding = defaults.string(forKey: "defaultEnding") ?? "lf"
        recentLimit = max(1, defaults.object(forKey: "recentLimit") as? Int ?? 20)
        snapshotInterval = max(5, defaults.object(forKey: "snapshotInterval") as? Double ?? 10)
        externalChanges = defaults.object(forKey: "externalChanges") as? Bool ?? true
        fontName = defaults.string(forKey: "fontName") ?? "Menlo"
        fontSize = defaults.double(forKey: "fontSize")
        lineSpacing = defaults.double(forKey: "lineSpacing")
        tabWidth = defaults.integer(forKey: "tabWidth")
        spaces = defaults.bool(forKey: "spaces")
        autoIndent = defaults.bool(forKey: "autoIndent")
        wrap = defaults.bool(forKey: "wrap")
        lineNumbers = defaults.bool(forKey: "lineNumbers")
        invisibles = defaults.bool(forKey: "invisibles")
        currentLine = defaults.bool(forKey: "currentLine")
        appearance = defaults.string(forKey: "appearance") ?? "system"
        restoreSession = defaults.bool(forKey: "restoreSession")
        toolbar = defaults.bool(forKey: "toolbar")
        observeApplicationAppearance()
    }

    func applyThemePreset(_ preset: ThemePreset) {
        switch preset {
        case .defaults: theme = AppTheme()
        case .mixed: theme = AppTheme(sidebar: RegionTheme(mode: "light", backgroundHex: "#FFFFFF"), chrome: RegionTheme(), editor: RegionTheme(mode: "dark"))
        case .mint: theme = AppTheme(sidebar: RegionTheme(mode: "light", backgroundHex: "#EAF5EF"), chrome: RegionTheme(mode: "light", backgroundHex: "#F0F7F3"), editor: RegionTheme(mode: "light", backgroundHex: "#F5FBF7"))
        }
    }

    func reload() {
        let saved = EditorSettings(defaults: defaults)
        interfaceLanguage = saved.interfaceLanguage
        theme = saved.theme
        comparisonDifferenceTheme = saved.comparisonDifferenceTheme
        textHighlightTheme = saved.textHighlightTheme
        defaultEncoding = saved.defaultEncoding
        defaultEnding = saved.defaultEnding
        recentLimit = saved.recentLimit
        snapshotInterval = saved.snapshotInterval
        externalChanges = saved.externalChanges
        fontName = saved.fontName
        fontSize = saved.fontSize
        lineSpacing = saved.lineSpacing
        tabWidth = saved.tabWidth
        spaces = saved.spaces
        autoIndent = saved.autoIndent
        wrap = saved.wrap
        lineNumbers = saved.lineNumbers
        invisibles = saved.invisibles
        currentLine = saved.currentLine
        appearance = saved.appearance
        restoreSession = saved.restoreSession
        toolbar = saved.toolbar
        shortcuts = saved.shortcuts
    }

    @MainActor func palette(for region: AppearanceRegion, fallback: NSAppearance) -> RegionPalette {
        let regionTheme = theme[region]
        let highlights = region == .editor ? textHighlightTheme : TextHighlightTheme()
        if let cached = paletteCache[region], cached.theme == regionTheme, cached.highlights == highlights,
           cached.globalAppearance == appearance, cached.fallbackName == fallback.name {
            return cached.palette
        }
        let base = appearance == "dark" ? NSAppearance(named: .darkAqua)! : appearance == "light" ? NSAppearance(named: .aqua)! : fallback
        let palette = RegionPalette(theme: regionTheme, region: region, fallback: base, highlights: highlights)
        // Each region replaces its previous entry, including during color-picker drags.
        paletteCache[region] = PaletteCacheEntry(theme: regionTheme, highlights: highlights, globalAppearance: appearance, fallbackName: fallback.name, palette: palette)
        return palette
    }

    private func observeApplicationAppearance() {
        guard appearanceObservation == nil, let application = NSApp else { return }
        observedAppearanceName = application.effectiveAppearance.name
        appearanceObservation = application.observe(\.effectiveAppearance, options: [.new]) { [weak self] application, _ in
            let name = application.effectiveAppearance.name
            let publish = { [weak self] in
                guard let self, self.observedAppearanceName != name else { return }
                self.observedAppearanceName = name
                self.objectWillChange.send()
            }
            // Keep hosted SwiftUI regions synchronized with the native appearance transition.
            if Thread.isMainThread { publish() }
            else { DispatchQueue.main.async(execute: publish) }
        }
    }

    func applyAppearance() {
        observeApplicationAppearance()
        NSApp?.appearance = appearance == "dark" ? NSAppearance(named: .darkAqua) : appearance == "light" ? NSAppearance(named: .aqua) : nil
    }

    var font: NSFont { NSFont(name: fontName, size: max(8, min(48, fontSize))) ?? .monospacedSystemFont(ofSize: max(8, min(48, fontSize)), weight: .regular) }
}
