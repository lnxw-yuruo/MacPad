import Foundation

@main struct FileAccessSmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("macpad-file-access-\(UUID())")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("files")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("draft.txt")
        try Data("draft".utf8).write(to: file)
        var starts = 0, stops = 0, allowed = true, stale = false, creationFails = false
        var moved = root
        let backend = FileBookmarkBackend(create: { if creationFails { throw CocoaError(.fileWriteNoPermission) }; return Data($0.path.utf8) }, resolve: { _ in (moved, stale) }, start: { _ in starts += 1; return allowed }, stop: { _ in stops += 1 })
        let store = base.appendingPathComponent("store")
        let access = FileAccessService(directory: store, backend: backend)
        do { try access.remember(URL(string: "https://example.invalid/file")!); preconditionFailure("remote URL granted") } catch {}
        try access.remember(root)
        starts = 0; stops = 0
        var lease: FileAccessLease? = try access.acquire(file)
        precondition(lease!.url.path == FileAccessService.canonical(file).path && starts == 1 && stops == 0)
        lease = nil
        precondition(stops == 1)
        allowed = false
        do { _ = try access.acquire(file); preconditionFailure("denied bookmark opened") } catch {}
        let preserved = try Data(contentsOf: file)
        precondition(stops == 1 && String(data: preserved, encoding: .utf8) == "draft")
        allowed = true
        let outside = base.appendingPathComponent("outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)
        do { _ = try access.acquire(root.appendingPathComponent("escape/a")); preconditionFailure("symlink escaped") } catch {}
        try fm.createSymbolicLink(at: root.appendingPathComponent("dangling"), withDestinationURL: outside.appendingPathComponent("missing"))
        do { _ = try access.acquire(root.appendingPathComponent("dangling/a")); preconditionFailure("dangling symlink escaped") } catch {}
        moved = base.appendingPathComponent("renamed")
        try fm.moveItem(at: root, to: moved)
        stale = true
        creationFails = true
        let stoppedBeforeFailure = stops
        do { _ = try access.acquire(file); preconditionFailure("failed renewal accepted") } catch {}
        precondition(stops == stoppedBeforeFailure + 1)
        creationFails = false
        let renewed = try access.acquire(file)
        precondition(renewed.url.path == FileAccessService.canonical(moved.appendingPathComponent("draft.txt")).path)
        renewed.close(); renewed.close()
        do { _ = try access.acquire(file); preconditionFailure("old path retained") } catch {}
        stale = false
        let reloaded = FileAccessService(directory: store, backend: backend)
        let current = try reloaded.acquire(moved.appendingPathComponent("draft.txt"))
        let stopsBeforeClose = stops
        DispatchQueue.concurrentPerform(iterations: 30) { _ in current.close() }
        precondition(stops == stopsBeforeClose + 1)
        let remapped = base.appendingPathComponent("renamed-again")
        try fm.moveItem(at: moved, to: remapped)
        try reloaded.remap(from: moved, to: remapped)
        precondition(!reloaded.hasGrant(for: moved) && reloaded.hasGrant(for: remapped))
        let corruptDirectory = base.appendingPathComponent("corrupt-grants")
        try fm.createDirectory(at: corruptDirectory, withIntermediateDirectories: true)
        let corruptFile = corruptDirectory.appendingPathComponent("file-access.json")
        try Data("bad grants".utf8).write(to: corruptFile)
        let corrupt = FileAccessService(directory: corruptDirectory, backend: backend)
        precondition(corrupt.lastLoadError != nil)
        try corrupt.remember(remapped)
        precondition(corrupt.lastLoadError == nil && corrupt.hasGrant(for: remapped))
        let backup = try fm.contentsOfDirectory(at: corruptDirectory, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("file-access.corrupt-") }!
        let corruptBytes = try Data(contentsOf: backup)
        precondition(corruptBytes == Data("bad grants".utf8))
        let real = FileAccessService(directory: base.appendingPathComponent("real-backend"))
        do {
            try real.remember(remapped)
            precondition(real.hasGrant(for: remapped))
            // An unsigned CLI has no sandbox extension; start may return false.
            do { let actual = try real.acquire(remapped); actual.close() }
            catch { precondition(error is FileAccessService.Failure) }
        } catch {
            // ScopedBookmarksAgent is unavailable to this unsigned CLI in some
            // hosts. Creation errors must be surfaced without persisting a grant.
            precondition(!real.hasGrant(for: remapped))
            print("System bookmark creation unavailable to unsigned CLI: \(error.localizedDescription)")
        }
        let attributes = try fm.attributesOfItem(atPath: store.appendingPathComponent("file-access.json").path)
        precondition((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try collisions(in: base)
        try batch(in: base)
        try await workspace(in: base)
        try migration(in: base)
        print("File access smoke passed")
    }
    static func collisions(in base: URL) throws {
        let fm = FileManager.default
        for mode in ["remap", "resolve", "batch"] {
            let directory = base.appendingPathComponent("collision-" + mode)
            let source = directory.appendingPathComponent("source")
            let destination = directory.appendingPathComponent("destination")
            let sourceChild = source.appendingPathComponent("child")
            let destinationChild = destination.appendingPathComponent("child")
            let phantom = destination.appendingPathComponent("phantom")
            try fm.createDirectory(at: sourceChild, withIntermediateDirectories: true)
            try fm.createDirectory(at: destinationChild, withIntermediateDirectories: true)
            try fm.createDirectory(at: phantom, withIntermediateDirectories: true)
            var moved = false, generation = 0
            let backend = FileBookmarkBackend(create: { url in generation += 1; return Data("\(generation)|\(url.path)".utf8) }, resolve: { data in
                let path = String(data: data, encoding: .utf8)!.split(separator: "|", maxSplits: 1).last.map(String.init)!
                let old = FileAccessService.canonical(source).path
                if moved && (path == old || path.hasPrefix(old + "/")) {
                    return (URL(fileURLWithPath: FileAccessService.canonical(destination).path + path.dropFirst(old.count)), true)
                }
                return (URL(fileURLWithPath: path), false)
            }, start: { _ in true }, stop: { _ in })
            let store = directory.appendingPathComponent("grants")
            let access = FileAccessService(directory: store, backend: backend)
            for url in [source, sourceChild, destination, destinationChild, phantom] { try access.remember(url) }
            let before = try FileAccessService.decode(Data(contentsOf: access.storageURL))
            let oldDestinationBookmark = before.grants.first { $0.path == FileAccessService.canonical(destination).path }!.bookmark
            try fm.removeItem(at: destination)
            try fm.moveItem(at: source, to: destination)
            moved = true
            if mode == "remap" { try access.remap(from: source, to: destination) }
            else if mode == "batch" {
                let results = access.acquireBatch([source, sourceChild])
                try results[source]!.get().close()
                try results[sourceChild]!.get().close()
            } else { try access.acquire(source).close() }
            let persisted = try FileAccessService.decode(Data(contentsOf: access.storageURL))
            precondition(Set(persisted.grants.map(\.path)).count == persisted.grants.count)
            precondition(!persisted.grants.contains { $0.path == FileAccessService.canonical(phantom).path }, "stale destination descendant retained: " + mode)
            precondition(persisted.grants.first { $0.path == FileAccessService.canonical(destination).path }!.bookmark != oldDestinationBookmark)
            let reloaded = FileAccessService(directory: store, backend: backend)
            precondition(reloaded.lastLoadError == nil)
            try reloaded.acquire(destination).close()
            try reloaded.acquire(destinationChild).close()
        }
    }
    static func batch(in base: URL) throws {
        let fm = FileManager.default
        let original = base.appendingPathComponent("batch")
        let moved = base.appendingPathComponent("batch-moved")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let first = original.appendingPathComponent("first.txt")
        let second = original.appendingPathComponent("second.txt")
        var resolved = original
        var starts = 0, stops = 0
        let backend = FileBookmarkBackend(create: { Data($0.path.utf8) }, resolve: { _ in (resolved, false) }, start: { _ in starts += 1; return true }, stop: { _ in stops += 1 })
        let access = FileAccessService(directory: base.appendingPathComponent("batch-grants"), backend: backend)
        try access.remember(original)
        starts = 0; stops = 0
        try fm.moveItem(at: original, to: moved)
        resolved = moved
        let results = access.acquireBatch([first, second, original, URL(fileURLWithPath: "/ungranted")])
        let one = try results[first]!.get()
        let two = try results[second]!.get()
        let root = try results[original]!.get()
        precondition(one.url.path == FileAccessService.canonical(moved.appendingPathComponent("first.txt")).path)
        precondition(two.url.path == FileAccessService.canonical(moved.appendingPathComponent("second.txt")).path)
        precondition(starts == 1 && stops == 0)
        one.close(); two.close()
        precondition(stops == 0)
        root.close()
        precondition(stops == 1)
        do { _ = try results[URL(fileURLWithPath: "/ungranted")]!.get(); preconditionFailure("batch granted unrelated path") } catch {}
        do { _ = try access.acquire(first); preconditionFailure("batch retained obsolete path") } catch {}
    }
    @MainActor static func workspace(in base: URL) async throws {
        let fm = FileManager.default
        let root = base.appendingPathComponent("workspace")
        try fm.createDirectory(at: root.appendingPathComponent("folder"), withIntermediateDirectories: true)
        var resolved = root
        var allowed = true
        let backend = FileBookmarkBackend(create: { Data($0.path.utf8) }, resolve: { _ in (resolved, false) }, start: { _ in allowed }, stop: { _ in })
        let access = FileAccessService(directory: base.appendingPathComponent("workspace-grants"), backend: backend)
        let workspace = WorkspaceService()
        workspace.fileAccess = access
        workspace.open(root)
        await workspace.waitForLoads()
        precondition(workspace.root?.children?.count == 1 && workspace.root?.error == nil)
        let saved = workspace.snapshot!
        resolved = base.appendingPathComponent("moved-workspace")
        try fm.moveItem(at: root, to: resolved)
        workspace.restore(saved)
        await workspace.waitForLoads()
        precondition(workspace.root?.url.path == FileAccessService.canonical(resolved).path && workspace.root?.children?.count == 1)
        allowed = false
        workspace.restore(workspace.snapshot!)
        await workspace.waitForLoads()
        precondition(workspace.root?.error != nil && workspace.root?.children == nil)
    }
    static func migration(in base: URL) throws {
        let fm = FileManager.default
        let malformed: [String: Any] = ["fontSize": Double.nan, "lineSpacing": 1000, "tabWidth": 2.5, "snapshotInterval": 0, "recentLimit": 10000, "wrap": 1, "appearance": "invalid", "shortcuts": ["save": ["unexpected"]], "regionTheme": Data("{}".utf8)]
        precondition(SessionContainerMigration.sanitizedPreferences(malformed).isEmpty)
        let valid = SessionContainerMigration.sanitizedPreferences(["fontSize": 18, "wrap": true, "tabWidth": 4, "shortcuts": ["save": "cmd+s"]])
        precondition(valid.count == 4)
        let source = base.appendingPathComponent("legacy")
        let container = base.appendingPathComponent("container")
        let draft = SessionSnapshot(documents: [DocumentSnapshot(id: UUID(), url: nil, text: "legacy draft", encoding: .utf8, lineEnding: .lf, hasBOM: false, selectionLocation: 0, selectionLength: 0, scrollOffset: 0)], selectedID: nil)
        try SessionService(url: source.appendingPathComponent("session.json")).save(draft)
        let newer = SessionSnapshot(documents: [], selectedID: nil, sequence: 90)
        try SessionService(url: container.appendingPathComponent("session.json")).save(newer)
        let original = try Data(contentsOf: source.appendingPathComponent("session.json"))
        let current = try Data(contentsOf: container.appendingPathComponent("session.json"))
        let plist = try PropertyListSerialization.data(fromPropertyList: ["fontSize": 17, "unknownSecret": "omit"], format: .xml, options: 0)
        try plist.write(to: source.appendingPathComponent("preferences.plist"))
        let result = try SessionContainerMigration.importBackup(from: source, into: container)
        precondition(result.snapshot?.documents.first?.text == "legacy draft")
        precondition(result.preferences["fontSize"] as? Double == 17 && result.preferences["unknownSecret"] == nil)
        let retained = try Data(contentsOf: source.appendingPathComponent("session.json"))
        let untouched = try Data(contentsOf: container.appendingPathComponent("session.json"))
        precondition(retained == original && untouched == current)
        let second = try SessionContainerMigration.importBackup(from: source, into: container)
        precondition(second.alreadyImported && second.archiveURL.path == result.archiveURL.path)
        let broken = base.appendingPathComponent("broken")
        try fm.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("bad".utf8).write(to: broken.appendingPathComponent("session.json"))
        do { _ = try SessionContainerMigration.importBackup(from: broken, into: container); preconditionFailure("corrupt import accepted") } catch {}
        let escape = base.appendingPathComponent("escape-import")
        try fm.createDirectory(at: escape, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: escape.appendingPathComponent("session.json"), withDestinationURL: source.appendingPathComponent("session.json"))
        do { _ = try SessionContainerMigration.importBackup(from: escape, into: container); preconditionFailure("symlink import accepted") } catch {}
    }
}
