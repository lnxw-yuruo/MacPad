import Foundation
import Darwin
import CryptoKit

/// The journal writer imports only backups whose owning instance has released its lock.
final class SessionEmergencyStore: @unchecked Sendable {
    private let accessLock = NSRecursiveLock()
    struct Recovery: Sendable {
        let url: URL
        let data: Data
        let snapshot: SessionSnapshot
        var identifier: String {
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return "emergency-\(url.lastPathComponent)-\(digest)"
        }
    }

    private let directory: URL
    let url: URL
    private var descriptor: Int32 = -1

    init(directory: URL) {
        self.directory = directory
        url = directory.appendingPathComponent("session-emergency-\(UUID().uuidString).json")
    }

    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

    func save(_ snapshot: SessionSnapshot) throws {
        accessLock.lock(); defer { accessLock.unlock() }
        if descriptor < 0 {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let lockURL = url.appendingPathExtension("lock")
            let opened = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
            guard opened >= 0 else { throw Self.posixError() }
            guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
                let failure = Self.posixError()
                Darwin.close(opened)
                throw failure
            }
            descriptor = opened
        }
        try SessionService(url: url).save(snapshot)
    }

    /// Caller must own the journal lock for the entire import and cleanup operation.
    func recoverable() throws -> [Recovery] {
        accessLock.lock(); defer { accessLock.unlock() }
        let entries = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
        let candidates = entries.filter {
            $0 != url && ($0.lastPathComponent == "session-emergency.json" ||
                ($0.lastPathComponent.hasPrefix("session-emergency-") && $0.pathExtension == "json"))
        }.sorted { left, right in
            let lhs = (try? left.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhs = (try? right.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhs == rhs ? left.path < right.path : lhs < rhs
        }
        var recoveries: [Recovery] = []
        for candidate in candidates {
            let values = try candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let lockURL = candidate.appendingPathExtension("lock")
            let lock = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
            guard lock >= 0 else { throw Self.posixError() }
            defer { Darwin.close(lock) }
            guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
                guard errno == EWOULDBLOCK || errno == EAGAIN else { throw Self.posixError() }
                continue
            }
            let data = try Data(contentsOf: candidate)
            guard let snapshot = try SessionService(url: candidate).load() else { continue }
            recoveries.append(Recovery(url: candidate, data: data, snapshot: snapshot))
        }
        return recoveries
    }

    func clear(_ recoveries: [Recovery]) throws {
        accessLock.lock(); defer { accessLock.unlock() }
        for recovery in recoveries {
            guard FileManager.default.fileExists(atPath: recovery.url.path) else { continue }
            guard try Data(contentsOf: recovery.url) == recovery.data else { throw CocoaError(.fileWriteFileExists) }
            try SessionService(url: recovery.url).clear()
            try? FileManager.default.removeItem(at: recovery.url.appendingPathExtension("lock"))
        }
        try SessionService(url: url).clear()
    }

    private static func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}
