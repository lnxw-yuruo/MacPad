import SwiftUI

struct ShortcutDefinition: Identifiable {
    let id: String
    let title: String
    let value: String
}

enum ShortcutConfiguration {
    static let definitions = [
        ShortcutDefinition(id: "new", title: "新建", value: "cmd+n"),
        ShortcutDefinition(id: "open", title: "打开", value: "cmd+o"),
        ShortcutDefinition(id: "save", title: "保存", value: "cmd+s"),
        ShortcutDefinition(id: "saveAs", title: "另存为", value: "cmd+shift+s"),
        ShortcutDefinition(id: "close", title: "关闭标签", value: "cmd+w"),
        ShortcutDefinition(id: "find", title: "查找", value: "cmd+f"),
        ShortcutDefinition(id: "replace", title: "替换", value: "cmd+option+f"),
        ShortcutDefinition(id: "next", title: "查找下一个", value: "cmd+g"),
        ShortcutDefinition(id: "previous", title: "查找上一个", value: "cmd+shift+g"),
        ShortcutDefinition(id: "goto", title: "跳转行", value: "cmd+l")]

    static func parse(_ value: String) -> KeyboardShortcut? {
        let normalized = value.lowercased()
        let parts: [String]
        if normalized.hasSuffix("++") {
            parts = normalized.dropLast(2).split(separator: "+", omittingEmptySubsequences: false).map(String.init) + ["+"]
        } else {
            parts = normalized.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        }
        guard let last = parts.last, parts.count >= 2 else { return nil }
        let special: [String: KeyEquivalent] = ["tab": .tab, "up": .upArrow, "down": .downArrow]
        guard let key = special[last] ?? (last.count == 1 ? KeyEquivalent(last.first!) : nil) else { return nil }
        let flags = Set(parts.dropLast())
        guard flags.count == parts.count - 1,
              flags.isSubset(of: ["cmd", "shift", "option", "ctrl"]),
              flags.contains("cmd") || flags.contains("ctrl") else { return nil }
        var modifiers: EventModifiers = []
        if flags.contains("cmd") { modifiers.insert(.command) }
        if flags.contains("shift") { modifiers.insert(.shift) }
        if flags.contains("option") { modifiers.insert(.option) }
        if flags.contains("ctrl") { modifiers.insert(.control) }
        return KeyboardShortcut(key, modifiers: modifiers)
    }
    static func validate(_ values: [String: String]) -> String? {
        var seen = Set<KeyboardShortcut>()
        let reserved = Set(FixedCommandShortcut.allCases.map(\.shortcut) +
            ["cmd+q", "cmd+h", "cmd+option+h", "cmd+option+d", "cmd+m", "cmd+z", "cmd+shift+z", "cmd+x", "cmd+c", "cmd+v", "cmd+option+shift+v", "cmd+a"].compactMap(parse))
        for definition in definitions {
            let value = values[definition.id] ?? definition.value
            guard let shortcut = parse(value) else { return LF("%@的格式无效，例如 cmd+shift+s。", L(definition.title)) }
            if reserved.contains(shortcut) { return LF("%@与标准系统或现有菜单快捷键冲突。", L(definition.title)) }
            guard seen.insert(shortcut).inserted else { return LF("%@与另一操作的快捷键冲突。", L(definition.title)) }
        }
        return nil
    }
}

/// One registry drives fixed menu equivalents and custom-shortcut conflict validation.
enum FixedCommandShortcut: String, CaseIterable {
    case openFolder = "cmd+shift+o"
    case saveAll = "cmd+option+s"
    case duplicateLine = "cmd+d"
    case compareFiles = "cmd+shift+c"
    case moveLineUp = "ctrl+shift+up"
    case moveLineDown = "ctrl+shift+down"
    case joinLines = "cmd+j"
    case sidebar = "cmd+ctrl+s"
    case nextTab = "ctrl+tab"
    case previousTab = "ctrl+shift+tab"
    case zoomIn = "cmd++"
    case zoomOut = "cmd+-"
    case resetZoom = "cmd+0"
    case settings = "cmd+,"
    case workspaceSearch = "cmd+shift+f"

    var shortcut: KeyboardShortcut { ShortcutConfiguration.parse(rawValue)! }
}
