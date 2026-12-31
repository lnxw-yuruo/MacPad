import SwiftUI

// Isolated defaults for the production localization helper.
enum MacPadEnvironment { static let defaults = UserDefaults.standard }

@main
struct ShortcutAssertions {
    static func main() throws {
        func check(_ condition: Bool, _ name: String) throws {
            if !condition { throw NSError(domain: name, code: 1) }
        }
        try check(ShortcutConfiguration.validate([:]) == nil, "default shortcuts remain valid")
        for key in ["cmd+d", "cmd+shift+c", "cmd+option+d", "cmd+shift+o", "cmd+,", "cmd+ctrl+s", "cmd+option+s", "cmd+shift+f", "cmd++", "cmd+-", "cmd+0", "cmd+j"] {
            try check(ShortcutConfiguration.validate(["save": key]) != nil, "fixed menu collision: \(key)")
        }
        try check(ShortcutConfiguration.validate(["save": "cmd+shift+p"]) == nil, "free shortcut accepted")
        try check(ShortcutConfiguration.validate(["save": "cmd+n"]) != nil, "custom command duplicate rejected")
        try check(ShortcutConfiguration.parse("cmd++") != nil, "zoom-in shortcut parses")
        try check(ShortcutConfiguration.parse("cmd+cmd+s") == nil, "duplicate modifiers rejected")
        print("Shortcut assertions passed")
    }
}
