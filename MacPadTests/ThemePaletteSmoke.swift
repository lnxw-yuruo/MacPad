import AppKit

@main struct ThemePaletteSmoke {
    @MainActor static func main() {
        let dark = NSAppearance(named: .darkAqua)!
        let light = NSAppearance(named: .aqua)!
        let expected: [(SyntaxRole, UInt32, UInt32)] = [
            (.keyword, 0x569CD6, 0x0000FF),
            (.controlKeyword, 0xC586C0, 0xAF00DB),
            (.tag, 0x569CD6, 0x800000),
            (.attribute, 0x9CDCFE, 0xE50000),
            (.jsonKey, 0x9CDCFE, 0x0451A5),
            (.cssProperty, 0x9CDCFE, 0xE50000),
            (.cssSelector, 0xD7BA7D, 0x800000),
            (.cssValue, 0xCE9178, 0x0451A5),
            (.type, 0x4EC9B0, 0x267F99),
            (.function, 0xDCDCAA, 0x795E26),
            (.constructor, 0xDCDCAA, 0x795E26),
            (.property, 0x9CDCFE, 0x001080),
            (.variable, 0x9CDCFE, 0x001080),
            (.parameter, 0x9CDCFE, 0x001080),
            (.string, 0xCE9178, 0xA31515),
            (.number, 0xB5CEA8, 0x098658),
            (.literal, 0x569CD6, 0x0000FF),
            (.comment, 0x6A9955, 0x008000),
            (.annotation, 0x4EC9B0, 0x267F99),
            (.operator, 0xD4D4D4, 0x000000),
            (.punctuation, 0xD4D4D4, 0x000000),
            (.heading, 0x569CD6, 0x800000),
            (.link, 0xD4D4D4, 0x000000),
            (.emphasis, 0xC586C0, 0x800080),
            (.escape, 0xD7BA7D, 0xEE0000)
        ]
        for (role, darkHex, lightHex) in expected {
            expect(SyntaxTheme.color(for: role, appearance: dark), darkHex, "Dark+ \(role)")
            expect(SyntaxTheme.color(for: role, appearance: light), lightHex, "Light+ \(role)")
        }
        precondition(Set(expected.map { $0.0 }) == Set(SyntaxRole.allCases))
        for (appearance, foreground, background, selection, gutter, border) in [
            (dark, UInt32(0xD4D4D4), UInt32(0x1E1E1E), UInt32(0x264F78), UInt32(0x858585), UInt32(0x282828)),
            (light, UInt32(0x000000), UInt32(0xFFFFFF), UInt32(0xADD6FF), UInt32(0x237893), UInt32(0xEEEEEE))
        ] {
            expect(SyntaxTheme.foregroundColor(appearance: appearance), foreground, "editor foreground")
            expect(SyntaxTheme.backgroundColor(appearance: appearance), background, "editor background")
            expect(SyntaxTheme.selectionColor(appearance: appearance), selection, "selection")
            expect(SyntaxTheme.gutterForegroundColor(appearance: appearance), gutter, "gutter")
            expect(SyntaxTheme.currentLineBorderColor(appearance: appearance), border, "current line border")
            precondition(SyntaxTheme.currentLineColor(appearance: appearance).alphaComponent == 0)
            let text = luminance(SyntaxTheme.foregroundColor(appearance: appearance))
            let surface = luminance(SyntaxTheme.backgroundColor(appearance: appearance))
            precondition((max(text, surface) + 0.05) / (min(text, surface) + 0.05) >= 7)
        }
        let captures: [(String, String, SyntaxRole)] = [
            ("attribute", "java", .annotation),
            ("attribute", "html", .attribute),
            ("property", "xml", .attribute),
            ("property", "java", .property),
            ("property", "css", .cssProperty),
            ("tag", "css", .cssSelector),
            ("tag", "html", .tag),
            ("attribute", "css", .cssSelector),
            ("string.special", "css", .cssValue),
            ("string.special.key", "json", .jsonKey),
            ("keyword.control", "swift", .controlKeyword),
            ("keyword.control.conditional", "python", .controlKeyword),
            ("conditional", "python", .controlKeyword),
            ("repeat", "java", .controlKeyword),
            ("keyword", "java", .keyword)
        ]
        for (capture, language, role) in captures {
            precondition(SyntaxRole(capture: capture, language: language) == role)
        }
        print("Theme palette smoke passed")
    }

    static func luminance(_ color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.sRGB)!
        func linear(_ component: CGFloat) -> CGFloat {
            component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    static func expect(_ color: NSColor, _ hex: UInt32, _ label: String) {
        let rgb = color.usingColorSpace(.sRGB)!
        let actual = UInt32((rgb.redComponent * 255).rounded()) << 16
            | UInt32((rgb.greenComponent * 255).rounded()) << 8
            | UInt32((rgb.blueComponent * 255).rounded())
        precondition(actual == hex, "\(label) expected \(String(hex, radix: 16)), got \(String(actual, radix: 16))")
        precondition(rgb.alphaComponent == 1, "\(label) must remain opaque")
    }
}
