import AppKit

enum ComparisonDifferenceColorRole: String, CaseIterable, Codable, Hashable {
    case removedRow
    case insertedRow
    case removedInline
    case insertedInline
}

struct ComparisonDifferenceTheme: Codable, Equatable {
    var removedRowHex: String?
    var insertedRowHex: String?
    var removedInlineHex: String?
    var insertedInlineHex: String?

    init(removedRowHex: String? = nil, insertedRowHex: String? = nil,
         removedInlineHex: String? = nil, insertedInlineHex: String? = nil) {
        self.removedRowHex = removedRowHex
        self.insertedRowHex = insertedRowHex
        self.removedInlineHex = removedInlineHex
        self.insertedInlineHex = insertedInlineHex
    }

    func hex(for role: ComparisonDifferenceColorRole) -> String? {
        switch role {
        case .removedRow: return removedRowHex
        case .insertedRow: return insertedRowHex
        case .removedInline: return removedInlineHex
        case .insertedInline: return insertedInlineHex
        }
    }

    mutating func setHex(_ hex: String?, for role: ComparisonDifferenceColorRole) {
        switch role {
        case .removedRow: removedRowHex = hex
        case .insertedRow: insertedRowHex = hex
        case .removedInline: removedInlineHex = hex
        case .insertedInline: insertedInlineHex = hex
        }
    }
}

/// Opaque, background-adapted diff colors prevent stacked overlays changing hue.
struct ComparisonDifferencePalette {
    private let removedLine: NSColor
    private let insertedLine: NSColor
    private let removedText: NSColor
    private let insertedText: NSColor

    init(background: NSColor, foreground: NSColor, custom: ComparisonDifferenceTheme = ComparisonDifferenceTheme()) {
        let dark = RegionPalette.contrast(.white, background) > RegionPalette.contrast(.black, background)
        let removed = Self.accent(for: .removedRow, dark: dark, custom: custom)
        let inserted = Self.accent(for: .insertedRow, dark: dark, custom: custom)
        let rowStrength: CGFloat = dark ? 0.14 : 0.24
        let textStrength: CGFloat = dark ? 0.34 : 0.44
        removedLine = Self.tint(removed, strength: custom.hex(for: .removedRow) == nil ? rowStrength : 0.62,
                                 on: background, foreground: foreground)
        insertedLine = Self.tint(inserted, strength: custom.hex(for: .insertedRow) == nil ? rowStrength : 0.62,
                                  on: background, foreground: foreground)
        let removedInline = Self.accent(for: .removedInline, dark: dark, custom: custom)
        let insertedInline = Self.accent(for: .insertedInline, dark: dark, custom: custom)
        removedText = Self.tint(removedInline, strength: custom.hex(for: .removedInline) == nil ? textStrength : 0.78,
                                on: removedLine, foreground: foreground)
        insertedText = Self.tint(insertedInline, strength: custom.hex(for: .insertedInline) == nil ? textStrength : 0.78,
                                 on: insertedLine, foreground: foreground)
    }

    func rowColor(for kind: ComparisonRowKind, side: FileComparisonSide) -> NSColor {
        switch kind {
        case .equal: return .clear
        case .added: return side == .right ? insertedLine : .clear
        case .deleted: return side == .left ? removedLine : .clear
        case .changed: return side == .left ? removedLine : insertedLine
        }
    }

    func inlineColor(for side: FileComparisonSide) -> NSColor {
        side == .left ? removedText : insertedText
    }

    static func defaultAccent(for role: ComparisonDifferenceColorRole, background: NSColor) -> NSColor {
        let dark = RegionPalette.contrast(.white, background) > RegionPalette.contrast(.black, background)
        return accent(for: role, dark: dark, custom: ComparisonDifferenceTheme())
    }

    private static func accent(for role: ComparisonDifferenceColorRole, dark: Bool,
                               custom: ComparisonDifferenceTheme) -> NSColor {
        if let color = custom.hex(for: role).flatMap(RegionPalette.color(hex:)) { return color }
        switch role {
        case .removedRow, .removedInline:
            return RegionPalette.color(hex: dark ? "#EC6B76" : "#D73A49")!
        case .insertedRow, .insertedInline:
            return RegionPalette.color(hex: dark ? "#64BC89" : "#26854A")!
        }
    }

    private static func tint(_ accent: NSColor, strength: CGFloat, on background: NSColor, foreground: NSColor) -> NSColor {
        let base = background.usingColorSpace(.sRGB)!
        let color = accent.usingColorSpace(.sRGB)!
        let requiredContrast = min(4.5, RegionPalette.contrast(foreground, background))
        var amount = strength
        for _ in 0..<12 {
            let mixed = NSColor(srgbRed: base.redComponent + (color.redComponent - base.redComponent) * amount,
                                green: base.greenComponent + (color.greenComponent - base.greenComponent) * amount,
                                blue: base.blueComponent + (color.blueComponent - base.blueComponent) * amount, alpha: 1)
            if RegionPalette.contrast(foreground, mixed) >= requiredContrast { return mixed }
            amount *= 0.7
        }
        return base
    }
}
