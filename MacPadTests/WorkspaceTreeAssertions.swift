import Foundation

@main
struct WorkspaceTreeAssertions {
    static func poll(_ semaphore: DispatchSemaphore) -> Bool { semaphore.wait(timeout: .now()) == .success }
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-tree-\(UUID())")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("folder/nested"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("hidden".utf8).write(to: root.appendingPathComponent(".config"))
        try Data("text".utf8).write(to: root.appendingPathComponent("file.txt"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
        let entered = DispatchSemaphore(value: 0)
        let cancelled = DispatchSemaphore(value: 0)
        let obsolete = root.appendingPathComponent("obsolete")
        let cancellable = WorkspaceService(directoryLoader: { url in
            if url == obsolete {
                entered.signal()
                do {
                    let end = Date().addingTimeInterval(3)
                    while Date() < end { try Task.checkCancellation(); Thread.sleep(forTimeInterval: 0.001) }
                } catch { cancelled.signal(); throw error }
                preconditionFailure("detached directory listing must receive cancellation within watchdog")
            }
            return try WorkspaceService.directoryEntries(at: url)
        })
        cancellable.open(obsolete)
        let startDeadline = Date().addingTimeInterval(2)
        var didEnter = false
        while Date() < startDeadline {
            if poll(entered) { didEnter = true; break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        precondition(didEnter)
        cancellable.open(root)
        await cancellable.waitForLoads()
        let cancelDeadline = Date().addingTimeInterval(2)
        var didCancel = false
        while Date() < cancelDeadline {
            if poll(cancelled) { didCancel = true; break }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        precondition(didCancel, "switching roots forwards cancellation to detached directory worker")
        precondition(cancellable.root?.url == root.resolvingSymlinksInPath() && cancellable.root?.children?.count == 4, "obsolete root cannot publish stale children")
        let workspace = WorkspaceService()
        workspace.open(root)
        await workspace.waitForLoads()
        let node = workspace.root!
        precondition(node.children?.count == 4, "hidden entries are visible")
        let folder = node.children!.first { $0.url.lastPathComponent == "folder" }!
        precondition(folder.children == nil, "descendants load only on expansion")
        let link = node.children!.first { $0.url.lastPathComponent == "loop" }!
        precondition(!link.isExpandable, "symlinks cannot form directory cycles")
        workspace.setExpanded(folder, expanded: true)
        await workspace.waitForLoads()
        precondition(folder.children?.count == 1)
        let saved = workspace.snapshot!
        let restored = WorkspaceService()
        restored.restore(saved)
        await restored.waitForLoads()
        precondition(restored.root?.children?.first { $0.url.lastPathComponent == "folder" }?.children?.count == 1)
        workspace.setExpanded(node, expanded: false)
        let collapsed = WorkspaceService()
        collapsed.restore(workspace.snapshot!)
        await collapsed.waitForLoads()
        let collapsedFolder = collapsed.root!.children!.first { $0.url.lastPathComponent == "folder" }!
        precondition(collapsedFolder.children == nil, "collapsed ancestors defer descendant reads")
        collapsed.setExpanded(collapsed.root!, expanded: true)
        await collapsed.waitForLoads()
        precondition(collapsedFolder.children?.count == 1)
        collapsed.sidebarVisible = false
        precondition(collapsed.snapshot?.sidebarVisible == false)
        try Data().write(to: root.appendingPathComponent("new.txt"))
        collapsed.refresh()
        await collapsed.waitForLoads()
        precondition(collapsed.root?.children?.count == 5, "refresh reads current entries")
        workspace.open(root.appendingPathComponent("missing"))
        await workspace.waitForLoads()
        precondition(workspace.root?.error != nil, "missing roots show recoverable inline errors")
        let old = try JSONDecoder().decode(SessionSnapshot.self, from: Data("{\"documents\":[]}".utf8))
        precondition(old.workspace == nil)
        let snapshot = SessionSnapshot(documents: [], selectedID: nil, workspace: saved)
        let decoded = try JSONDecoder().decode(SessionSnapshot.self, from: JSONEncoder().encode(snapshot))
        precondition(decoded.workspace == saved)
        print("Workspace tree assertions passed")
    }
}
