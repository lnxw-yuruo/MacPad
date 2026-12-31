import AppKit

@main struct FileManagementSmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = MacPadEnvironment.testRoot!
        let root = base.appendingPathComponent("files")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let store = base.appendingPathComponent("session")
        var state: AppState? = AppState(sessionDirectory: store)
        state!.settings.restoreSession = true
        state!.workspace.open(root)
        let rootWithoutSlash = URL(fileURLWithPath: root.standardizedFileURL.path, isDirectory: false)
        state!.workspace.restore(WorkspaceSnapshot(rootURL: rootWithoutSlash, expandedPaths: [rootWithoutSlash.path]))
        let rootFile = try state!.createWorkspaceItem(in: rootWithoutSlash, name: "root-file.txt", isDirectory: false)
        let fromFileParent = try state!.createWorkspaceItem(in: rootFile.deletingLastPathComponent(), name: "root-parent-created.txt", isDirectory: false)
        precondition(fm.fileExists(atPath: fromFileParent.path))
        let rootWithSlash = URL(fileURLWithPath: root.standardizedFileURL.path, isDirectory: true)
        do { _ = try state!.renameWorkspaceItem(WorkspaceNode(url: rootWithSlash, isDirectory: true), to: "forbidden-root"); preconditionFailure("root directory URL variation renamed") } catch { }
        do { _ = try state!.trashWorkspaceItem(WorkspaceNode(url: rootWithSlash, isDirectory: true), trash: { _ in preconditionFailure("root directory URL variation trashed") }); preconditionFailure("root directory URL variation accepted") } catch { }
        let folder = try state!.createWorkspaceItem(in: root, name: "folder", isDirectory: true)
        let file = try state!.createWorkspaceItem(in: folder, name: "draft.txt", isDirectory: false)
        try Data("disk".utf8).write(to: file)
        do { _ = try state!.createWorkspaceItem(in: folder, name: "draft.txt", isDirectory: false); preconditionFailure("collision accepted") } catch { }
        for name in ["", ".", "..", "a/b", "a:b", "a\0b"] {
            do { _ = try state!.createWorkspaceItem(in: root, name: name, isDirectory: false); preconditionFailure("invalid name accepted") } catch { }
        }
        state!.open(file)
        for _ in 0..<100 where state!.active?.url != file { try await Task.sleep(nanoseconds: 20_000_000) }
        let document = state!.active!
        document.text = "dirty content"
        document.selection = NSRange(location: 2, length: 3)
        let id = document.id
        let oldDisk = document.diskData
        let editor = state!.surface(for: document)
        editor.select(NSRange(location: 2, length: 3))
        let folderSibling = try state!.createWorkspaceItem(in: root, name: "folder-sibling.txt", isDirectory: false)
        state!.open(folderSibling)
        for _ in 0..<100 where state!.active?.url != folderSibling { try await Task.sleep(nanoseconds: 20_000_000) }
        let siblingDocument = state!.active!
        state!.selectedID = id
        let node = WorkspaceNode(url: folder, isDirectory: true)
        state!.workspace.setExpanded(node, expanded: true)
        let renamed = try state!.renameWorkspaceItem(node, to: "renamed")
        let newFile = renamed.appendingPathComponent("draft.txt")
        precondition(document.url == newFile && document.id == id && document.diskData == oldDisk)
        precondition(document.surface === editor && state!.selectedID == id)
        precondition(siblingDocument.url == folderSibling, "sibling prefix must remain untouched")
        precondition(document.text == "dirty content" && document.selection == NSRange(location: 2, length: 3))
        precondition(state!.recent.contains(newFile) && state!.workspace.expandedPaths.contains(renamed.path))
        let conflict = try state!.createWorkspaceItem(in: root, name: "conflict", isDirectory: true)
        do { _ = try state!.renameWorkspaceItem(WorkspaceNode(url: renamed, isDirectory: true), to: conflict.lastPathComponent); preconditionFailure("rename clobbered") } catch { }
        precondition(document.url == newFile && document.text == "dirty content")
        do { _ = try state!.renameWorkspaceItem(node, to: "missing"); preconditionFailure("missing source renamed") } catch { }
        precondition(document.url == newFile)
        precondition(state!.prepareTermination())
        state = nil
        state = AppState(sessionDirectory: store)
        let restored = state!.documents.first { $0.id == id }!
        precondition(state!.selectedID == id)
        precondition(restored.url == newFile && restored.text == "dirty content" && restored.selection == NSRange(location: 2, length: 3))
        let renamedNode = WorkspaceNode(url: renamed, isDirectory: true)
        var trashCalls = 0
        let cancelled = try state!.trashWorkspaceItem(renamedNode, confirm: { _ in false }, trash: { _ in trashCalls += 1 })
        precondition(!cancelled)
        precondition(trashCalls == 0 && state!.documents.contains { $0.id == id })
        do { _ = try state!.trashWorkspaceItem(renamedNode, confirm: { _ in true }, trash: { _ in throw CocoaError(.fileWriteNoPermission) }); preconditionFailure("trash failure ignored") } catch { }
        precondition(state!.documents.contains { $0.id == id } && restored.text == "dirty content")
        let movedOutside = base.appendingPathComponent("saved-as.txt")
        let trashedFolder = try state!.trashWorkspaceItem(renamedNode, confirm: { item in item.url = movedOutside; return true }, trash: { url in try fm.moveItem(at: url, to: base.appendingPathComponent("simulated-trash")) })
        precondition(trashedFolder)
        precondition(state!.documents.contains { $0.id == id }, "Save As outside trashed folder must remain open")
        let otherFolder = try state!.createWorkspaceItem(in: root, name: "other", isDirectory: true)
        let first = try state!.createWorkspaceItem(in: otherFolder, name: "first.txt", isDirectory: false)
        let second = try state!.createWorkspaceItem(in: otherFolder, name: "second.txt", isDirectory: false)
        state!.open(first)
        do { _ = try state!.renameWorkspaceItem(WorkspaceNode(url: otherFolder, isDirectory: true), to: "pending"); preconditionFailure("pending open renamed") } catch { }
        do { _ = try state!.trashWorkspaceItem(WorkspaceNode(url: otherFolder, isDirectory: true), trash: { _ in preconditionFailure("pending open trashed") }); preconditionFailure("pending open accepted") } catch { }
        for _ in 0..<100 where state!.active?.url != first { try await Task.sleep(nanoseconds: 20_000_000) }
        state!.active!.text = "first dirty"
        state!.open(second)
        for _ in 0..<100 where state!.active?.url != second { try await Task.sleep(nanoseconds: 20_000_000) }
        state!.active!.text = "second dirty"
        var decisions = 0
        let otherNode = WorkspaceNode(url: otherFolder, isDirectory: true)
        let cancelledSecond = try state!.trashWorkspaceItem(otherNode, confirm: { _ in decisions += 1; return decisions < 2 }, trash: { _ in preconditionFailure("cancelled folder trashed") })
        precondition(!cancelledSecond && decisions == 2 && state!.documents.contains { $0.url == first } && state!.documents.contains { $0.url == second })
        decisions = 0
        let trashedOthers = try state!.trashWorkspaceItem(otherNode, confirm: { _ in decisions += 1; return true }, trash: { try fm.moveItem(at: $0, to: base.appendingPathComponent("trashed-other")) })
        precondition(trashedOthers && decisions == 2 && !state!.documents.contains { $0.url == first || $0.url == second })
        let sibling = try state!.createWorkspaceItem(in: root, name: "other-sibling.txt", isDirectory: false)
        precondition(!FileManagementService.contains(sibling, in: otherFolder), "path prefix must respect component boundaries")
        let tabSource = try state!.createWorkspaceItem(in: root, name: "tab-source.txt", isDirectory: false)
        let tabDestination = try state!.createWorkspaceItem(in: root, name: "tab-destination.txt", isDirectory: false)
        state!.open(tabSource)
        for _ in 0..<100 where state!.active?.url != tabSource { try await Task.sleep(nanoseconds: 20_000_000) }
        let sourceDraft = state!.active!
        sourceDraft.text = "source draft"
        state!.open(tabDestination)
        for _ in 0..<100 where state!.active?.url != tabDestination { try await Task.sleep(nanoseconds: 20_000_000) }
        let destinationDraft = state!.active!
        destinationDraft.text = "destination draft"
        try fm.removeItem(at: tabDestination)
        do { _ = try state!.renameWorkspaceItem(WorkspaceNode(url: tabSource, isDirectory: false), to: "tab-destination.txt"); preconditionFailure("rename collided with a stale destination tab") } catch { }
        precondition(sourceDraft.url == tabSource && sourceDraft.text == "source draft" && destinationDraft.url == tabDestination && destinationDraft.text == "destination draft")
        precondition(fm.fileExists(atPath: tabSource.path) && !fm.fileExists(atPath: tabDestination.path))
        let tabFolder = try state!.createWorkspaceItem(in: root, name: "tab-folder", isDirectory: true)
        let tabFolderFile = try state!.createWorkspaceItem(in: tabFolder, name: "draft.txt", isDirectory: false)
        let staleFolder = try state!.createWorkspaceItem(in: root, name: "stale-folder", isDirectory: true)
        let staleFolderFile = try state!.createWorkspaceItem(in: staleFolder, name: "draft.txt", isDirectory: false)
        state!.open(tabFolderFile)
        for _ in 0..<100 where state!.active?.url != tabFolderFile { try await Task.sleep(nanoseconds: 20_000_000) }
        let folderDraft = state!.active!
        folderDraft.text = "folder source draft"
        state!.open(staleFolderFile)
        for _ in 0..<100 where state!.active?.url != staleFolderFile { try await Task.sleep(nanoseconds: 20_000_000) }
        let staleFolderDraft = state!.active!
        staleFolderDraft.text = "folder destination draft"
        try fm.removeItem(at: staleFolder)
        do { _ = try state!.renameWorkspaceItem(WorkspaceNode(url: tabFolder, isDirectory: true), to: "stale-folder"); preconditionFailure("folder rename collided with a descendant destination tab") } catch { }
        precondition(folderDraft.url == tabFolderFile && folderDraft.text == "folder source draft" && staleFolderDraft.url == staleFolderFile && staleFolderDraft.text == "folder destination draft")
        let pendingDestination = try state!.createWorkspaceItem(in: root, name: "pending-destination.txt", isDirectory: false)
        state!.open(pendingDestination)
        try fm.removeItem(at: pendingDestination)
        do { _ = try state!.renameWorkspaceItem(WorkspaceNode(url: tabSource, isDirectory: false), to: "pending-destination.txt"); preconditionFailure("rename collided with a pending destination open") } catch { }
        precondition(fm.fileExists(atPath: tabSource.path))
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        let recentSource = try state!.createWorkspaceItem(in: root, name: "recent-source.txt", isDirectory: false)
        let recentDestination = root.standardizedFileURL.appendingPathComponent("recent-destination.txt")
        state!.recent = [recentSource, recentDestination, folderSibling]
        _ = try state!.renameWorkspaceItem(WorkspaceNode(url: recentSource, isDirectory: false), to: recentDestination.lastPathComponent)
        precondition(state!.recent == [recentDestination, folderSibling], "rename preserves first-occurrence recent order and removes stale destination duplicates")
        precondition(MacPadEnvironment.defaults.stringArray(forKey: "recent") == [recentDestination.path, folderSibling.path])
        let caseFile = try state!.createWorkspaceItem(in: root, name: "case.txt", isDirectory: false)
        let caseRenamed = try state!.renameWorkspaceItem(WorkspaceNode(url: caseFile, isDirectory: false), to: "CASE.txt")
        precondition(caseRenamed.lastPathComponent == "CASE.txt" && fm.fileExists(atPath: caseRenamed.path))
        let target = base.appendingPathComponent("outside")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        do { _ = try state!.createWorkspaceItem(in: link, name: "escape.txt", isDirectory: false); preconditionFailure("created through symlink") } catch { }
        let newLink = try state!.renameWorkspaceItem(WorkspaceNode(url: link, isDirectory: true, isSymbolicLink: true), to: "renamed-link")
        precondition(fm.fileExists(atPath: target.path))
        let trashedLink = try state!.trashWorkspaceItem(WorkspaceNode(url: newLink, isDirectory: true, isSymbolicLink: true), confirm: { _ in true }, trash: { try fm.moveItem(at: $0, to: base.appendingPathComponent("trashed-link")) })
        precondition(trashedLink)
        precondition(fm.fileExists(atPath: target.path))
        let broken = root.appendingPathComponent("broken")
        try fm.createSymbolicLink(at: broken, withDestinationURL: base.appendingPathComponent("missing-target"))
        do { _ = try state!.createWorkspaceItem(in: root, name: "broken", isDirectory: false); preconditionFailure("broken link overwritten") } catch { }
        do { _ = try state!.renameWorkspaceItem(WorkspaceNode(url: caseRenamed, isDirectory: false), to: "broken"); preconditionFailure("broken link clobbered") } catch { }
        precondition(try! fm.destinationOfSymbolicLink(atPath: broken.path).contains("missing-target"))
        do { _ = try state!.renameWorkspaceItem(state!.workspace.root!, to: "root"); preconditionFailure("root renamed") } catch { }
        precondition(state!.prepareTermination())
        state = nil
        let finalState = AppState(sessionDirectory: store)
        precondition(!finalState.documents.contains { $0.url == first || $0.url == second }, "trashed tabs stay removed on restart")
        let cleanStore = base.appendingPathComponent("clean-session")
        var cleanState: AppState? = AppState(sessionDirectory: cleanStore)
        cleanState!.workspace.open(root)
        cleanState!.close(cleanState!.active!)
        cleanState!.open(caseRenamed)
        for _ in 0..<100 where cleanState!.active?.url != caseRenamed { try await Task.sleep(nanoseconds: 20_000_000) }
        let cleaned = try cleanState!.trashWorkspaceItem(WorkspaceNode(url: caseRenamed, isDirectory: false), confirm: { _ in preconditionFailure("clean tab prompted") }, trash: { try fm.moveItem(at: $0, to: base.appendingPathComponent("clean-trash")) })
        precondition(cleaned && cleanState!.documents.isEmpty && cleanState!.selectedID == nil)
        precondition(cleanState!.prepareTermination())
        cleanState = nil
        let emptyRestart = AppState(sessionDirectory: cleanStore)
        precondition(emptyRestart.documents.isEmpty && emptyRestart.selectedID == nil)
        let unavailableStore = base.appendingPathComponent("unavailable-session")
        let unavailable = AppState(sessionDirectory: unavailableStore, createJournal: { _ in throw CocoaError(.fileWriteNoPermission) })
        unavailable.workspace.open(root)
        let retained = try unavailable.createWorkspaceItem(in: root, name: "retained.txt", isDirectory: false)
        unavailable.active!.url = retained
        unavailable.active!.text = "retained during session failure"
        let retainedRenamed = try unavailable.renameWorkspaceItem(WorkspaceNode(url: retained, isDirectory: false), to: "retained-renamed.txt")
        precondition(unavailable.active!.url == retainedRenamed && unavailable.active!.text == "retained during session failure")
        precondition(unavailable.sessionIssue != nil && unavailable.error == nil)
        precondition(unavailable.prepareTermination())
        print("PASS file management creation, validation, no-clobber rename, dirty session, cancellation, failure, Save As and symlink safety")
    }
}
