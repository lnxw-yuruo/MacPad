import Foundation
import CoreFoundation
import CryptoKit

/// Explicitly selected backups only: no path derived from HOME or attempts to
/// reach outside the sandbox. Imports are archives, never replacements of the
/// live container journal or its newer preferences.
enum SessionContainerMigration {
    /// Immutable transfer record. `preferences` is constructed only by the
    /// sanitizer below and contains Swift value scalars, String collections,
    /// and Data; it never contains mutable Foundation reference containers.
    struct Result: @unchecked Sendable {
        let archiveURL: URL
        let snapshot: SessionSnapshot?
        let emergencySnapshots: [SessionSnapshot]
        let preferences: [String: Any]
        let grantsURL: URL?
        let alreadyImported: Bool
        let warning: String?
    }
    static func importBackup(from selectedDirectory: URL, into directory: URL, preferencesURL: URL? = nil) throws -> Result {
        let fm = FileManager.default
        guard selectedDirectory.isFileURL, directory.isFileURL, preferencesURL?.isFileURL != false else { throw CocoaError(.fileReadUnsupportedScheme) }
        let started = selectedDirectory.startAccessingSecurityScopedResource()
        let prefsStarted = preferencesURL?.startAccessingSecurityScopedResource() ?? false
        defer {
            if started { selectedDirectory.stopAccessingSecurityScopedResource() }
            if prefsStarted { preferencesURL?.stopAccessingSecurityScopedResource() }
        }
        let source = FileAccessService.canonical(selectedDirectory)
        let target = FileAccessService.canonical(directory)
        guard source.path != target.path, !target.path.hasPrefix(source.path + "/"),
              try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { throw CocoaError(.fileReadInvalidFileName) }
        let archiveRoot = target.appendingPathComponent("imported-backups")
        try fm.createDirectory(at: archiveRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = archiveRoot.appendingPathComponent(".staging-\(UUID())")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let raw = staging.appendingPathComponent("originals")
        let recovery = staging.appendingPathComponent("recovery")
        try fm.createDirectory(at: raw, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let fixedNames: Set<String> = ["session.json", "session-v2.json", "session-v2.backup.json", "session.journal", "file-access.json", "preferences.plist"]
        let entries = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]).filter {
            fixedNames.contains($0.lastPathComponent) || $0.lastPathComponent == "session-emergency.json" || ($0.lastPathComponent.hasPrefix("session-emergency-") && $0.pathExtension == "json")
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var digest = SHA256()
        for entry in entries {
            let values = try entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  FileAccessService.canonical(entry).deletingLastPathComponent().path == source.path else { throw CocoaError(.fileReadNoPermission) }
            let data = try Data(contentsOf: entry)
            digest.update(data: Data(entry.lastPathComponent.utf8)); digest.update(data: data)
            let copy = raw.appendingPathComponent(entry.lastPathComponent)
            _ = fm.createFile(atPath: copy.path, contents: nil, attributes: [.posixPermissions: 0o600])
            try data.write(to: copy)
        }
        if let preferencesURL {
            guard !entries.contains(where: { $0.lastPathComponent == "preferences.plist" }) else { throw CocoaError(.fileWriteFileExists) }
            let values = try preferencesURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
            let data = try Data(contentsOf: preferencesURL)
            digest.update(data: Data("preferences.plist".utf8)); digest.update(data: data)
            let copy = raw.appendingPathComponent("preferences.plist")
            _ = fm.createFile(atPath: copy.path, contents: nil, attributes: [.posixPermissions: 0o600])
            try data.write(to: copy)
        }
        guard !entries.isEmpty || preferencesURL != nil else { throw CocoaError(.fileReadCorruptFile) }
        let grants = raw.appendingPathComponent("file-access.json")
        if fm.fileExists(atPath: grants.path) { _ = try FileAccessService.decode(Data(contentsOf: grants)) }
        var preferences: [String: Any] = [:]
        let prefs = raw.appendingPathComponent("preferences.plist")
        if fm.fileExists(atPath: prefs.path) {
            guard let decoded = try PropertyListSerialization.propertyList(from: Data(contentsOf: prefs), format: nil) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            preferences = sanitizedPreferences(decoded)
        }
        // Recover a disposable copy; journal truncation/recovery must never
        // modify the source or the retained original backup bytes.
        try fm.copyItem(at: raw, to: recovery)
        var journal: SessionJournal? = try SessionJournal.recover(directory: recovery)
        let snapshot = journal!.hasRecoveredSession ? journal!.snapshot : nil
        let warning = journal!.recoveryWarning
        let emergency = try SessionEmergencyStore(directory: recovery).recoverable().map(\.snapshot)
        let hasSessionFiles = entries.contains { $0.lastPathComponent.hasPrefix("session") }
        guard !hasSessionFiles || snapshot != nil || !emergency.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        journal = nil
        let identifier = digest.finalize().map { String(format: "%02x", $0) }.joined()
        let archive = archiveRoot.appendingPathComponent(identifier)
        let exists = fm.fileExists(atPath: archive.path)
        if !exists { try fm.moveItem(at: staging, to: archive) }
        return Result(archiveURL: archive, snapshot: snapshot, emergencySnapshots: emergency, preferences: preferences,
                      grantsURL: fm.fileExists(atPath: grants.path) || fm.fileExists(atPath: archive.appendingPathComponent("originals/file-access.json").path) ? archive.appendingPathComponent("originals/file-access.json") : nil,
                      alreadyImported: exists, warning: warning)
    }
    /// Property lists are untrusted import data. Keep only settings whose
    /// scalar type and range match the editor's supported controls.
    static func sanitizedPreferences(_ values: [String: Any]) -> [String: Any] {
        var result: [String: Any] = [:]
        let boolKeys = ["spaces", "autoIndent", "wrap", "lineNumbers", "invisibles", "currentLine", "restoreSession", "toolbar", "externalChanges"]
        for key in boolKeys {
            if let number = values[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { result[key] = number.boolValue }
        }
        let ranges: [String: ClosedRange<Double>] = ["fontSize": 8...48, "lineSpacing": 0...20, "tabWidth": 1...16, "snapshotInterval": 5...300, "recentLimit": 1...100]
        for (key, range) in ranges {
            guard let number = values[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
            let value = number.doubleValue
            guard value.isFinite, range.contains(value) else { continue }
            if key == "tabWidth" || key == "recentLimit" {
                if value.rounded() == value { result[key] = Int(value) }
            } else { result[key] = value }
        }
        let enumerated: [String: Set<String>] = ["appearance": ["system", "light", "dark"], "interfaceLanguage": ["system", "en", "zh-Hans", "ja"], "defaultEncoding": Set(TextEncoding.allCases.map(\.rawValue)), "defaultEnding": Set(LineEnding.allCases.map(\.rawValue))]
        for (key, choices) in enumerated {
            if let value = values[key] as? String, choices.contains(value) { result[key] = value }
        }
        if let font = values["fontName"] as? String, !font.isEmpty, font.count <= 200, !font.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { result["fontName"] = font }
        if let recent = values["recent"] as? [String], recent.count <= 100, recent.allSatisfy({ $0.hasPrefix("/") && $0.utf8.count <= 4096 && !$0.contains("\0") }) { result["recent"] = recent }
        if let shortcuts = values["shortcuts"] as? [String: String], shortcuts.count <= 10 {
            let commands: Set<String> = ["new", "open", "save", "saveAs", "close", "find", "replace", "next", "previous", "goto"]
            if shortcuts.allSatisfy({ commands.contains($0.key) && validShortcut($0.value) }) { result["shortcuts"] = shortcuts }
        }
        if let data = values["regionTheme"] as? Data, data.count <= 65_536,
           let theme = try? JSONDecoder().decode(ImportedTheme.self, from: data),
           [theme.sidebar, theme.chrome, theme.editor].allSatisfy({ region in
               guard ["inherit", "light", "dark"].contains(region.mode) else { return false }
               guard let color = region.backgroundHex else { return true }
               let digits = color.hasPrefix("#") ? String(color.dropFirst()) : color
               return digits.count == 6 && digits.allSatisfy { $0.isASCII && $0.isHexDigit }
           }) { result["regionTheme"] = data }
        return result
    }
    private struct ImportedTheme: Decodable {
        struct Region: Decodable { let mode: String; let backgroundHex: String? }
        let sidebar: Region
        let chrome: Region
        let editor: Region
    }
    private static func validShortcut(_ value: String) -> Bool {
        guard value.count <= 64 else { return false }
        let text = value.lowercased()
        let parts = text.hasSuffix("++") ? text.dropLast(2).split(separator: "+", omittingEmptySubsequences: false).map(String.init) + ["+"] : text.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2, let last = parts.last, last.count == 1 || ["tab", "up", "down"].contains(last) else { return false }
        let flags = Set(parts.dropLast())
        return flags.count == parts.count - 1 && flags.isSubset(of: ["cmd", "shift", "option", "ctrl"]) && (flags.contains("cmd") || flags.contains("ctrl")) && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

}
