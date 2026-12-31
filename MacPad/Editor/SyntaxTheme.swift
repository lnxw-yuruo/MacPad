import AppKit

/// Roles describe parsed syntax. They require no project index or language server.
enum SyntaxRole: String, CaseIterable, Sendable {
    case keyword, controlKeyword, type, function, constructor, property, variable, parameter
    case tag, attribute, jsonKey, cssProperty, cssSelector, cssValue
    case string, number, comment, annotation, literal, `operator`, punctuation
    case heading, link, escape, emphasis

    init?(capture: String, language: String? = nil) {
        let base = capture.split(separator: ".").first.map(String.init) ?? capture
        if language == "java", base == "attribute" {
            self = .annotation
        } else if language == "xml", base == "property" {
            self = .attribute
        } else if language == "css", base == "property" {
            self = .cssProperty
        } else if language == "css", base == "tag" || base == "attribute" {
            self = .cssSelector
        } else if language == "css", capture == "string.special" {
            self = .cssValue
        } else if capture == "string.special.key" {
            self = .jsonKey
        } else if base == "property" {
            self = .property
        } else if capture == "keyword.control" || capture.hasPrefix("keyword.control.") {
            self = .controlKeyword
        } else if capture.contains("parameter") {
            self = .parameter
        } else if capture.contains("escape") || base == "escape" {
            self = .escape
        } else {
            switch base {
            case "keyword": self = .keyword
            case "include", "repeat", "conditional", "exception": self = .controlKeyword
            case "type": self = .type
            case "tag": self = .tag
            case "function", "method": self = .function
            case "constructor": self = .constructor
            case "property", "field": self = .property
            case "variable": self = .variable
            case "string", "character": self = .string
            case "number", "float": self = .number
            case "comment": self = .comment
            case "attribute": self = .attribute
            case "annotation": self = .annotation
            case "constant", "boolean": self = .literal
            case "operator": self = .operator
            case "punctuation": self = .punctuation
            case "title", "heading": self = .heading
            case "uri", "link": self = .link
            case "markup":
                if capture.contains("heading") { self = .heading }
                else if capture.contains("link") { self = .link }
                else if capture.contains("raw") { self = .string }
                else { return nil }
            case "text":
                if capture.contains("title") { self = .heading }
                else if capture.contains("uri") || capture.contains("reference") { self = .link }
                else if capture.contains("strong") || capture.contains("emphasis") { self = .emphasis }
                else if capture.contains("literal") { self = .string }
                else { return nil }
            default: return nil
            }
        }
    }

    /// More specific roles win when multiple captures cover the same exact range.
    var priority: Int {
        switch self {
        case .variable: return 0
        case .punctuation, .operator: return 1
        case .string: return 2
        case .keyword, .controlKeyword, .literal, .number, .heading, .link, .emphasis: return 3
        case .type, .tag, .cssSelector, .parameter: return 4
        case .function, .constructor, .property, .jsonKey, .attribute, .cssProperty, .cssValue: return 5
        case .annotation: return 6
        case .escape: return 7
        case .comment: return 8
        }
    }
}

struct SyntaxToken: Equatable, Sendable {
    let range: NSRange
    let role: SyntaxRole
}

/// VS Code Dark+ and Light+ colors, adapted to Tree-sitter roles.
/// Sources and MIT attribution are bundled in ThirdPartyNotices/vscode-theme-SOURCE.md.
@MainActor enum SyntaxTheme {
    static func color(for role: SyntaxRole, appearance: NSAppearance) -> NSColor {
        let dark = isDark(appearance)
        let hex: UInt32
        switch role {
        case .keyword, .literal: hex = dark ? 0x569CD6 : 0x0000FF
        case .controlKeyword: hex = dark ? 0xC586C0 : 0xAF00DB
        case .type, .annotation: hex = dark ? 0x4EC9B0 : 0x267F99
        case .function, .constructor: hex = dark ? 0xDCDCAA : 0x795E26
        case .property, .variable, .parameter: hex = dark ? 0x9CDCFE : 0x001080
        case .jsonKey: hex = dark ? 0x9CDCFE : 0x0451A5
        case .tag: hex = dark ? 0x569CD6 : 0x800000
        case .attribute: hex = dark ? 0x9CDCFE : 0xE50000
        case .cssProperty: hex = dark ? 0x9CDCFE : 0xE50000
        case .cssSelector: hex = dark ? 0xD7BA7D : 0x800000
        case .cssValue: hex = dark ? 0xCE9178 : 0x0451A5
        case .string: hex = dark ? 0xCE9178 : 0xA31515
        case .number: hex = dark ? 0xB5CEA8 : 0x098658
        case .comment: hex = dark ? 0x6A9955 : 0x008000
        case .operator, .punctuation, .link: return foregroundColor(appearance: appearance)
        case .emphasis: hex = dark ? 0xC586C0 : 0x800080
        case .heading: hex = dark ? 0x569CD6 : 0x800000
        case .escape: hex = dark ? 0xD7BA7D : 0xEE0000
        }
        return color(hex: hex)
    }

    static func foregroundColor(appearance: NSAppearance) -> NSColor {
        color(hex: isDark(appearance) ? 0xD4D4D4 : 0x000000)
    }

    static func backgroundColor(appearance: NSAppearance) -> NSColor {
        color(hex: isDark(appearance) ? 0x1E1E1E : 0xFFFFFF)
    }

    static func selectionColor(appearance: NSAppearance) -> NSColor {
        color(hex: isDark(appearance) ? 0x264F78 : 0xADD6FF)
    }

    static func gutterForegroundColor(appearance: NSAppearance) -> NSColor {
        color(hex: isDark(appearance) ? 0x858585 : 0x237893)
    }

    static func currentLineColor(appearance: NSAppearance) -> NSColor { .clear }

    static func currentLineBorderColor(appearance: NSAppearance) -> NSColor {
        color(hex: isDark(appearance) ? 0x282828 : 0xEEEEEE)
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private static func color(hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}
