import Foundation
import Combine

@MainActor
final class WorkspaceService: ObservableObject {
    @Published private(set) var root: WorkspaceNode?
    @Published private(set) var revision = 0
    @Published var sidebarVisible = true { didSet { if sidebarVisible != oldValue && !restoring { onChange?() } } }
    private(set) var expandedPaths = Set<String>()
    var onChange: (() -> Void)?
    var describeError: (Error) -> String = { $0.localizedDescription }
    var fileAccess: FileAccessService?
    private var rootLease: FileAccessLease?
    private var restoring = false
    private var generation = 0
    private var tasks: [UUID: Task<Void, Never>] = [:]

    typealias DirectoryEntry = (URL, Bool, Bool)
    private let directoryLoader: @Sendable (URL) throws -> [DirectoryEntry]

    init(directoryLoader: @escaping @Sendable (URL) throws -> [DirectoryEntry] = { try WorkspaceService.directoryEntries(at: $0) }) {
        self.directoryLoader = directoryLoader
    }

    nonisolated static func directoryEntries(at url: URL) throws -> [DirectoryEntry] {
        // Hidden configuration files are intentionally included. Symbolic directories are leaves.
        try Task.checkCancellation()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let directory = try url.resourceValues(forKeys: keys)
        guard directory.isDirectory == true, directory.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let entries = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys)).map { child in
            try Task.checkCancellation()
            let values = try child.resourceValues(forKeys: keys)
            var directory = ObjCBool(values.isDirectory == true)
            if values.isSymbolicLink == true { _ = FileManager.default.fileExists(atPath: child.path, isDirectory: &directory) }
            return (url.appendingPathComponent(child.lastPathComponent), directory.boolValue, values.isSymbolicLink == true)
        }.sorted { left, right in
            try Task.checkCancellation()
            if left.1 != right.1 { return left.1 }
            return left.0.lastPathComponent.localizedStandardCompare(right.0.lastPathComponent) == .orderedAscending
        }
        try Task.checkCancellation()
        return entries
    }

    var snapshot: WorkspaceSnapshot? {
        root.map { WorkspaceSnapshot(rootURL: $0.url, expandedPaths: expandedPaths.sorted(), sidebarVisible: sidebarVisible) }
    }

    func open(_ url: URL) {
        if let fileAccess {
            do { try fileAccess.remember(url) }
            catch {
                generation += 1
                tasks.values.forEach { $0.cancel() }; tasks.removeAll()
                rootLease = nil
                let node = WorkspaceNode(url: url, isDirectory: true)
                node.error = describeError(error)
                root = node
                revision += 1
                onChange?()
                return
            }
        }
        restore(WorkspaceSnapshot(rootURL: url.standardizedFileURL.resolvingSymlinksInPath(), expandedPaths: [url.standardizedFileURL.resolvingSymlinksInPath().path]))
        onChange?()
    }

    func restore(_ snapshot: WorkspaceSnapshot) {
        restoring = true
        defer { restoring = false }
        generation += 1
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        let oldURL = snapshot.rootURL.standardizedFileURL
        rootLease = nil
        var url = fileAccess == nil ? oldURL.resolvingSymlinksInPath() : FileAccessService.canonical(oldURL)
        var accessError: Error?
        if let fileAccess {
            do { let lease = try fileAccess.acquire(oldURL); rootLease = lease; url = lease.url }
            catch { accessError = error }
        }
        expandedPaths = Set(snapshot.expandedPaths.compactMap { path in
            guard path == oldURL.path || path.hasPrefix(oldURL.path == "/" ? "/" : oldURL.path + "/") else { return nil }
            let suffix = String(path.dropFirst(oldURL.path.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return suffix.isEmpty ? url.path : url.appendingPathComponent(suffix).path
        })
        sidebarVisible = snapshot.sidebarVisible
        let node = WorkspaceNode(url: url, isDirectory: true)
        root = node
        if let accessError { node.error = describeError(accessError); revision += 1 }
        else { load(node) }
    }

    func setExpanded(_ node: WorkspaceNode, expanded: Bool) {
        guard node.isExpandable else { return }
        if expanded { expandedPaths.insert(node.url.path); load(node) }
        else { expandedPaths.remove(node.url.path) }
        revision += 1
        onChange?()
    }

    func refresh() {
        guard let saved = snapshot else { return }
        restore(saved)
    }

    func remapExpandedPaths(from source: URL, to destination: URL?) {
        expandedPaths = Set(expandedPaths.compactMap { path in
            let url = URL(fileURLWithPath: path)
            guard FileManagementService.contains(url, in: source) else { return path }
            return destination.map { FileManagementService.remap(url, from: source, to: $0).path }
        })
        refresh()
        onChange?()
    }

    func retry(_ node: WorkspaceNode) {
        node.children = nil
        load(node)
    }

    private func load(_ node: WorkspaceNode) {
        guard node.isExpandable, !node.isLoading else { return }
        if let children = node.children {
            for child in children where expandedPaths.contains(child.url.path) { load(child) }
            return
        }
        node.isLoading = true
        node.error = nil
        revision += 1
        let request = generation
        let id = UUID()
        let heldRootLease = rootLease
        let nodeLease: FileAccessLease?
        do { nodeLease = try fileAccess?.acquire(node.url) }
        catch {
            node.isLoading = false
            node.error = describeError(error)
            revision += 1
            return
        }
        let url = nodeLease?.url ?? node.url
        let loader = directoryLoader
        tasks[id] = Task {
            defer { tasks.removeValue(forKey: id) }
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    defer { withExtendedLifetime(heldRootLease) {}; withExtendedLifetime(nodeLease) {} }
                    try Task.checkCancellation()
                    return try loader(url)
                }
                let entries = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard generation == request, !Task.isCancelled else { return }
                node.children = entries.map { WorkspaceNode(url: $0.0, isDirectory: $0.1, isSymbolicLink: $0.2) }
                node.isLoading = false
                revision += 1
                if expandedPaths.contains(node.url.path) {
                    for child in node.children! where expandedPaths.contains(child.url.path) { load(child) }
                }
            } catch {
                guard generation == request, !Task.isCancelled else { return }
                node.isLoading = false
                node.error = describeError(error)
                revision += 1
            }
        }
    }

    func waitForLoads() async {
        while let task = tasks.values.first { await task.value }
    }
}
