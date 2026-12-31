import Foundation
import Darwin

struct DocumentSnapshot: Codable, Sendable {
    var id: UUID
    var url: URL?
    var text: String
    var savedText: String?
    var encoding: TextEncoding
    var lineEnding: LineEnding
    var hasBOM: Bool
    var selectionLocation: Int
    var selectionLength: Int
    var scrollOffset: Double
    var savedEncoding: TextEncoding? = nil
    var savedLineEnding: LineEnding? = nil
    var savedBOM: Bool? = nil
    var name: String? = nil
    var language: String? = nil
    var isLargeFile: Bool? = nil
    var largeLine: UInt64? = nil
    var scrollOffsetX: Double? = nil
    var tableAlignment: Bool? = nil
}
struct WorkspaceSnapshot: Codable, Equatable, Sendable {
    var rootURL: URL
    var expandedPaths: [String] = []
    var sidebarVisible: Bool = true
}

struct SessionSnapshot: Codable, Sendable {
    var documents: [DocumentSnapshot]
    var selectedID: UUID?
    var sequence: UInt64? = nil
    var workspace: WorkspaceSnapshot? = nil
    var needsStartupRecoveryMerge: Bool? = nil
    var importedBackupIDs: [String]? = nil
}
struct SessionService {
    let url: URL
    func load() throws -> SessionSnapshot? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(contentsOf: url))
        guard Set(snapshot.documents.map(\.id)).count == snapshot.documents.count,
              snapshot.documents.allSatisfy({ $0.selectionLocation >= 0 && $0.selectionLength >= 0 && $0.scrollOffset.isFinite && $0.scrollOffset >= 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return snapshot
    }
    func save(_ snapshot: SessionSnapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        while true {
            do { try handle.synchronize(); break }
            catch {
                let failure = error as NSError
                let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
                guard cause.domain == NSPOSIXErrorDomain, cause.code == Int(EINTR) else { throw error }
            }
        }
        try synchronizeDirectory()
    }
    func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
            try synchronizeDirectory()
        }
    }
    private func synchronizeDirectory() throws {
        let descriptor = Darwin.open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(descriptor) }
        while fsync(descriptor) != 0 {
            guard errno == EINTR else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
    }
}
