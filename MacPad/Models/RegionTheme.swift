import AppKit

enum AppearanceRegion: String, CaseIterable { case sidebar, chrome, editor }

struct RegionTheme: Codable, Equatable {
    var mode: String = "inherit"
    var backgroundHex: String?
}

struct AppTheme: Codable, Equatable {
    var sidebar = RegionTheme()
    var chrome = RegionTheme()
    var editor = RegionTheme()

    subscript(region: AppearanceRegion) -> RegionTheme {
        get {
            switch region {
            case .sidebar: return sidebar
            case .chrome: return chrome
            case .editor: return editor
            }
        }
        set {
            switch region {
            case .sidebar: sidebar = newValue
            case .chrome: chrome = newValue
            case .editor: editor = newValue
            }
        }
    }
}

enum ThemePreset: String, CaseIterable { case defaults, mixed, mint }

enum TextHighlightColorRole: String, CaseIterable { case selection, matching }

struct TextHighlightTheme: Codable, Equatable {
    var selectionHex: String?
    var matchingHex: String?

    func hex(for role: TextHighlightColorRole) -> String? {
        role == .selection ? selectionHex : matchingHex
    }

    mutating func setHex(_ hex: String?, for role: TextHighlightColorRole) {
        let normalized = hex.flatMap(RegionPalette.color(hex:)).map(RegionPalette.hex)
        if role == .selection { selectionHex = normalized }
        else { matchingHex = normalized }
    }
}

struct RegionPalette {
    let appearance: NSAppearance
    let background: NSColor
    let foreground: NSColor
    let secondary: NSColor
    let selection: NSColor
    let selectionForeground: NSColor
    let matchingBackground: NSColor
    let border: NSColor
    private let syntaxColors: [SyntaxRole: NSColor]
    let paletteSignature: String

    @MainActor init(theme: RegionTheme, region: AppearanceRegion, fallback: NSAppearance, highlights: TextHighlightTheme = TextHighlightTheme()) {
        let custom = theme.backgroundHex.flatMap(Self.color)
        let base = theme.mode == "dark" ? NSAppearance(named: .darkAqua)! : theme.mode == "light" ? NSAppearance(named: .aqua)! : fallback
        let dark = custom.map { Self.contrast(.white, $0) > Self.contrast(.black, $0) } ?? (base.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        if region == .editor || custom != nil {
            background = custom ?? SyntaxTheme.backgroundColor(appearance: appearance)
            foreground = custom == nil ? SyntaxTheme.foregroundColor(appearance: appearance) : (dark ? .white : .black)
            secondary = custom == nil ? SyntaxTheme.gutterForegroundColor(appearance: appearance) : Self.readable(SyntaxTheme.gutterForegroundColor(appearance: appearance), on: background)
            selection = (region == .editor ? highlights.selectionHex.flatMap(Self.color) : nil) ?? SyntaxTheme.selectionColor(appearance: appearance)
            selectionForeground = Self.readable(foreground, on: selection)
            border = custom == nil ? SyntaxTheme.currentLineBorderColor(appearance: appearance) : foreground.withAlphaComponent(0.22)
        } else {
            var bg = NSColor.windowBackgroundColor
            var fg = NSColor.labelColor
            var muted = NSColor.secondaryLabelColor
            var line = NSColor.separatorColor
            appearance.performAsCurrentDrawingAppearance {
                bg = bg.usingColorSpace(.deviceRGB) ?? bg
                fg = fg.usingColorSpace(.deviceRGB) ?? fg
                muted = muted.usingColorSpace(.deviceRGB) ?? muted
                line = line.usingColorSpace(.deviceRGB) ?? line
            }
            background = bg
            foreground = fg
            secondary = muted
            selection = (region == .editor ? highlights.selectionHex.flatMap(Self.color) : nil) ?? SyntaxTheme.selectionColor(appearance: appearance)
            selectionForeground = Self.readable(fg, on: selection)
            border = line
        }
        matchingBackground = (region == .editor ? highlights.matchingHex.flatMap(Self.color) : nil)
            ?? Self.color(hex: dark ? "#28583D" : "#B7E4C7")!
        let syntaxAppearance = appearance
        let syntaxBackground = background
        syntaxColors = Dictionary(uniqueKeysWithValues: SyntaxRole.allCases.map { role in
            let color = SyntaxTheme.color(for: role, appearance: syntaxAppearance)
            return (role, custom == nil ? color : Self.readable(color, on: syntaxBackground))
        })
        paletteSignature = ([appearance.name.rawValue] + [background, foreground, secondary, selection, selectionForeground, matchingBackground, border].map(Self.hex)).joined(separator: "|")
    }

    func syntaxColor(for role: SyntaxRole) -> NSColor {
        syntaxColors[role] ?? foreground
    }

    static func color(hex: String) -> NSColor? {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, digits.allSatisfy({ $0.isASCII && $0.isHexDigit }), let value = UInt32(digits, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    static func hex(_ color: NSColor) -> String {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        let bytes = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { component -> Int in
            guard component.isFinite else { return 0 }
            return Int((min(1, max(0, component)) * 255).rounded())
        }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }

    static func contrast(_ first: NSColor, _ second: NSColor) -> Double {
        let a = luminance(first), b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func luminance(_ color: NSColor) -> Double {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { value -> Double in
            let v = Double(value)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return components[0] * 0.2126 + components[1] * 0.7152 + components[2] * 0.0722
    }

    private static func readable(_ color: NSColor, on background: NSColor) -> NSColor {
        guard contrast(color, background) < 4.5 else { return color }
        let target: NSColor = contrast(.white, background) > contrast(.black, background) ? .white : .black
        for step in 1...100 {
            let candidate = color.blended(withFraction: CGFloat(step) / 100, of: target) ?? target
            if contrast(candidate, background) >= 4.5 { return candidate }
        }
        return target
    }
}

private var regionPaletteKey: UInt8 = 0
extension NSTextView {
    var regionPalette: RegionPalette? {
        get { (objc_getAssociatedObject(self, &regionPaletteKey) as? PaletteBox)?.value }
        set { objc_setAssociatedObject(self, &regionPaletteKey, newValue.map(PaletteBox.init), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}
private final class PaletteBox: NSObject {
    let value: RegionPalette
    init(_ value: RegionPalette) { self.value = value }
}
