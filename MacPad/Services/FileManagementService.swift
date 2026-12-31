import Foundation
import Darwin

/// Uses exclusive filesystem operations so existing entries, including dangling links, survive collisions.
enum FileManagementService {
    struct IncompleteRename: LocalizedError {
        let recoveryURL: URL
        var errorDescription: String? { "重命名未完成，原文件保留在 \(recoveryURL.path)。" }
    }

    static func contains(_ url: URL, in ancestor: URL) -> Bool {
        let path = url.standardizedFileURL.path
        let parent = ancestor.standardizedFileURL.path
        return path == parent || path.hasPrefix(parent == "/" ? "/" : parent + "/")
    }

    static func remap(_ url: URL, from source: URL, to destination: URL) -> URL {
        let suffix = url.standardizedFileURL.path.dropFirst(source.standardizedFileURL.path.count)
        return URL(fileURLWithPath: destination.standardizedFileURL.path + suffix)
    }

    static func validateName(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.contains(":"), !name.contains("\0") else {
            throw failure("文件名称无效。")
        }
    }

    static func failure(_ text: String) -> NSError {
        NSError(domain: "MacPad.FileManagement", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    static func isDirectory(_ url: URL) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw posixError(url) }
        return info.st_mode & S_IFMT == S_IFDIR
    }

    static func create(in directory: URL, name: String, isDirectory: Bool) throws -> URL {
        try validateName(name)
        guard try self.isDirectory(directory) else { throw failure("请选择普通文件夹。") }
        let target = directory.standardizedFileURL.appendingPathComponent(name)
        if isDirectory {
            guard mkdir(target.path, 0o755) == 0 else { throw posixError(target) }
        } else {
            let descriptor = Darwin.open(target.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            guard descriptor >= 0 else { throw posixError(target) }
            Darwin.close(descriptor)
        }
        return target
    }

    static func rename(_ source: URL, to name: String) throws -> URL {
        try validateName(name)
        let source = source.standardizedFileURL
        _ = try isDirectory(source)
        let destination = source.deletingLastPathComponent().appendingPathComponent(name)
        if source.lastPathComponent.utf8.elementsEqual(name.utf8) { return source }
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
        let initialError = posixError(destination)
        // A case-insensitive volume reports the original entry as a collision during a case-only move.
        let names = try FileManager.default.contentsOfDirectory(atPath: source.deletingLastPathComponent().path)
        guard source.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame,
              !names.contains(where: { $0.utf8.elementsEqual(name.utf8) }) else { throw initialError }
        let temporary = source.deletingLastPathComponent().appendingPathComponent(".MacPad-rename-\(UUID().uuidString)")
        guard renamex_np(source.path, temporary.path, UInt32(RENAME_EXCL)) == 0 else { throw posixError(source) }
        if renamex_np(temporary.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return destination }
        let moveError = posixError(destination)
        guard renamex_np(temporary.path, source.path, UInt32(RENAME_EXCL)) == 0 else {
            throw IncompleteRename(recoveryURL: temporary)
        }
        throw moveError
    }

    static func trash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }

    private static func posixError(_ url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
    }
}
