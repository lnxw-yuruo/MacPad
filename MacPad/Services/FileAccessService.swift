import Foundation
import Darwin

/// Injected operations keep denial, stale grants, and scope lifetimes testable.
struct FileBookmarkBackend {
    var create: (URL) throws -> Data
    var resolve: (Data) throws -> (url: URL, stale: Bool)
    var start: (URL) -> Bool
    var stop: (URL) -> Void
    static let system = FileBookmarkBackend(
        create: { try $0.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) },
        resolve: { data in
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
            return (url, stale)
        }, start: { $0.startAccessingSecurityScopedResource() }, stop: { $0.stopAccessingSecurityScopedResource() })
}

final class FileAccessLease: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var release: (() -> Void)?
    init(url: URL, release: @escaping () -> Void) { self.url = url; self.release = release }
    func close() {
        lock.lock()
        let action = release
        release = nil
        lock.unlock()
        action?()
    }
    deinit { close() }
}

/// All grant mutations are serialized. A lease owns its scope independently of
/// the service, so replacing a workspace never closes an in-flight operation.
final class FileAccessService: @unchecked Sendable {
    struct Grant: Codable {
        var path: String
        var directory: Bool
        var bookmark: Data
    }
    struct Store: Codable {
        var version = 1
        var grants: [Grant]
    }
    enum Failure: LocalizedError {
        case permission(URL), invalidStore
        var errorDescription: String? {
            switch self {
            case .permission(let url): return "File access is unavailable for \(url.path). Choose the file or containing folder again to grant access. Your unsaved text is preserved."
            case .invalidStore: return "The saved file access grants could not be read. The original grant file has been preserved."
            }
        }
    }
    let storageURL: URL
    private(set) var lastLoadError: Error?
    private let backend: FileBookmarkBackend
    private let lock = NSRecursiveLock()
    private var grants: [Grant] = []

    init(directory: URL, backend: FileBookmarkBackend = .system) {
        storageURL = directory.appendingPathComponent("file-access.json")
        self.backend = backend
        do {
            if FileManager.default.fileExists(atPath: storageURL.path) {
                grants = try Self.decode(Data(contentsOf: storageURL)).grants
            }
            lastLoadError = nil
        } catch { lastLoadError = error }
    }

    static func canonical(_ url: URL) -> URL {
        var components = url.standardizedFileURL.pathComponents
        var result = URL(fileURLWithPath: "/")
        var index = 1
        var links = 0
        // Resolve every prefix, including dangling links and Save As paths.
        // fileExists alone follows links and misses dangling-link escapes.
        while index < components.count {
            result.appendPathComponent(components[index])
            if let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: result.path) {
                links += 1
                guard links <= 40 else { return url.standardizedFileURL } // Preserve original; never broaden a cyclic grant.
                let target = destination.hasPrefix("/") ? URL(fileURLWithPath: destination) : result.deletingLastPathComponent().appendingPathComponent(destination)
                let remaining = Array(components.dropFirst(index + 1))
                components = normalizedComponents(target.pathComponents + remaining)
                result = URL(fileURLWithPath: "/")
                index = 1
            } else { index += 1 }
        }
        return result
    }
    private static func normalizedComponents(_ components: [String]) -> [String] {
        var result = ["/"]
        for component in components where component != "/" && component != "." {
            if component == ".." { if result.count > 1 { result.removeLast() } }
            else { result.append(component) }
        }
        return result
    }
    private static func contains(_ child: URL, _ parent: URL, directory: Bool) -> Bool {
        child.path == parent.path || (directory && child.path.hasPrefix(parent.path == "/" ? "/" : parent.path + "/"))
    }
    static func decode(_ data: Data) throws -> Store {
        let store = try JSONDecoder().decode(Store.self, from: data)
        guard store.version == 1, store.grants.allSatisfy({ $0.path.hasPrefix("/") && !$0.bookmark.isEmpty && normalizedComponents(URL(fileURLWithPath: $0.path).pathComponents).joined(separator: "/").replacingOccurrences(of: "//", with: "/") == $0.path }),
              Set(store.grants.map(\.path)).count == store.grants.count else { throw Failure.invalidStore }
        return store
    }
    /// Call only for an explicit Open/Save panel selection, never session paths.
    func remember(_ url: URL) throws {
        lock.lock(); defer { lock.unlock() }
        guard url.isFileURL else { throw Failure.permission(url) }
        let canonical = Self.canonical(url)
        guard canonical.isFileURL else { throw Failure.permission(url) }
        // A panel already grants access; this temporary scope is balanced if the
        // OS supplies an additional security-scoped reference.
        let started = backend.start(url)
        defer { if started { backend.stop(url) } }
        let bookmark = try backend.create(canonical)
        let directory = (try? canonical.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        var next = grants.filter { $0.path != canonical.path }
        next.append(Grant(path: canonical.path, directory: directory, bookmark: bookmark))
        if lastLoadError != nil {
            // Explicit panel reselection is the repair action. Preserve the
            // unreadable grant bytes before replacing the damaged store.
            let backup = storageURL.deletingLastPathComponent().appendingPathComponent("file-access.corrupt-\(UUID()).json")
            let bytes = try Data(contentsOf: storageURL)
            guard FileManager.default.createFile(atPath: backup.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        }
        try persist(next)
        grants = next
        lastLoadError = nil
    }
    func acquire(_ url: URL) throws -> FileAccessLease {
        lock.lock(); defer { lock.unlock() }
        if let error = lastLoadError { throw error }
        guard url.isFileURL else { throw Failure.permission(url) }
        let original = url.standardizedFileURL
        let lexical = grants.contains { Self.contains(original, URL(fileURLWithPath: $0.path), directory: $0.directory) } ? original : Self.canonical(original)
        let candidates = grants.indices.filter { Self.contains(lexical, URL(fileURLWithPath: grants[$0].path), directory: grants[$0].directory) }.sorted { grants[$0].path.count > grants[$1].path.count }
        for index in candidates {
            let grant = grants[index]
            let resolved = try backend.resolve(grant.bookmark)
            guard backend.start(resolved.url) else { throw Failure.permission(url) }
            var transferred = false
            defer { if !transferred { backend.stop(resolved.url) } }
            let root = Self.canonical(resolved.url)
            let old = URL(fileURLWithPath: grant.path)
            let suffix = String(lexical.path.dropFirst(old.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let target = Self.canonical(suffix.isEmpty ? root : root.appendingPathComponent(suffix))
            guard Self.contains(target, root, directory: grant.directory) else { throw Failure.permission(url) }
            if resolved.stale || root.path != grant.path {
                var next = grants
                next[index] = Grant(path: root.path, directory: grant.directory, bookmark: try backend.create(root))
                // A moved grant replaces every old-path grant in that subtree;
                // keeping old child grants could reopen unrelated replacements.
                next = next.enumerated().filter { $0.offset == index || (!Self.contains(URL(fileURLWithPath: $0.element.path), root, directory: true) && !Self.contains(URL(fileURLWithPath: $0.element.path), old, directory: true)) }.map(\.element)
                try persist(next)
                grants = next
            }
            transferred = true
            let stop = backend.stop
            return FileAccessLease(url: target) { stop(resolved.url) }
        }
        throw Failure.permission(url)
    }
    /// Restore a single snapshot against its original grant prefixes. A moved
    /// root is shared only by this batch; ordinary later requests to old paths
    /// remain denied. Each result owns an independent reference to the scope.
    func acquireBatch(_ urls: [URL]) -> [URL: Result<FileAccessLease, Error>] {
        lock.lock(); defer { lock.unlock() }
        let originalGrants = grants
        var roots: [String: Result<FileAccessLease, Error>] = [:]
        var results: [URL: Result<FileAccessLease, Error>] = [:]
        for url in urls {
            do {
                if let error = lastLoadError { throw error }
                guard url.isFileURL else { throw Failure.permission(url) }
                let original = url.standardizedFileURL
                let lexical = originalGrants.contains { Self.contains(original, URL(fileURLWithPath: $0.path), directory: $0.directory) } ? original : Self.canonical(original)
                guard let grant = originalGrants.filter({ Self.contains(lexical, URL(fileURLWithPath: $0.path), directory: $0.directory) }).max(by: { $0.path.count < $1.path.count }) else { throw Failure.permission(url) }
                if roots[grant.path] == nil {
                    do {
                        let resolved = try backend.resolve(grant.bookmark)
                        guard backend.start(resolved.url) else { throw Failure.permission(url) }
                        let stop = backend.stop
                        let root = Self.canonical(resolved.url)
                        let lease = FileAccessLease(url: root) { stop(resolved.url) }
                        if resolved.stale || root.path != grant.path {
                            if let index = grants.firstIndex(where: { $0.path == grant.path }) {
                                let renewed = Grant(path: root.path, directory: grant.directory, bookmark: try backend.create(root))
                                let next = grants.enumerated().compactMap { offset, current -> Grant? in
                                    if offset == index { return renewed }
                                    if Self.contains(URL(fileURLWithPath: current.path), root, directory: true) || Self.contains(URL(fileURLWithPath: current.path), URL(fileURLWithPath: grant.path), directory: true) { return nil }
                                    return current
                                }
                                try persist(next)
                                grants = next
                            }
                        }
                        roots[grant.path] = .success(lease)
                    } catch { roots[grant.path] = .failure(error) }
                }
                let rootLease = try roots[grant.path]!.get()
                let suffix = String(lexical.path.dropFirst(grant.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let target = Self.canonical(suffix.isEmpty ? rootLease.url : rootLease.url.appendingPathComponent(suffix))
                guard Self.contains(target, rootLease.url, directory: grant.directory) else { throw Failure.permission(url) }
                results[url] = .success(FileAccessLease(url: target) { withExtendedLifetime(rootLease) {} })
            } catch { results[url] = .failure(error) }
        }
        return results
    }
    func resolve(_ url: URL) throws -> URL {
        let lease = try acquire(url)
        defer { lease.close() }
        return lease.url
    }
    /// Rename/delete commands invalidate old paths, even if bookmark resolution
    /// has not yet observed the filesystem move.
    func remap(from source: URL, to destination: URL?) throws {
        lock.lock(); defer { lock.unlock() }
        if let error = lastLoadError { throw error }
        let source = Self.canonical(source)
        let destinationRoot = destination.map(Self.canonical)
        // The replaced destination's bookmarks describe its former identity,
        // including descendants that no longer belong to the moved source.
        var next = grants.filter {
            let url = URL(fileURLWithPath: $0.path)
            return !Self.contains(url, source, directory: true) && !(destinationRoot.map { Self.contains(url, $0, directory: true) } ?? false)
        }
        for grant in grants {
            guard Self.contains(URL(fileURLWithPath: grant.path), source, directory: true) else { continue }
            if let destination {
                let suffix = String(grant.path.dropFirst(source.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let mapped = Self.canonical(suffix.isEmpty ? destination : destination.appendingPathComponent(suffix))
                let bookmark = try backend.create(mapped)
                next.removeAll { $0.path == mapped.path }
                next.append(Grant(path: mapped.path, directory: grant.directory, bookmark: bookmark))
            }
        }
        try persist(next)
        grants = next
    }
    /// Import only missing paths; current container grants take precedence.
    func importGrants(from url: URL) throws {
        lock.lock(); defer { lock.unlock() }
        if let error = lastLoadError { throw error }
        let imported = try Self.decode(Data(contentsOf: url)).grants
        let existing = Set(grants.map(\.path))
        let next = grants + imported.filter { !existing.contains($0.path) }
        try persist(next)
        grants = next
    }
    func hasGrant(for url: URL) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return grants.contains { Self.contains(Self.canonical(url), URL(fileURLWithPath: $0.path), directory: $0.directory) }
    }
    private func persist(_ entries: [Grant]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Atomic replacement never leaves a partially encoded grant list.
        let data = try JSONEncoder().encode(Store(grants: entries))
        let temporary = storageURL.deletingLastPathComponent().appendingPathComponent(".file-access-\(UUID()).tmp")
        let fd = Darwin.open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(fd); try? fm.removeItem(at: temporary) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard Darwin.rename(temporary.path, storageURL.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let directory = Darwin.open(storageURL.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        guard directory >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(directory) }
        while fsync(directory) != 0 {
            guard errno == EINTR else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
    }
}
