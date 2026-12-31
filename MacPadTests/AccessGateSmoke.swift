import AppKit
import Combine

final class ImportCheckpointFailure: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    func arm() { lock.lock(); armed = true; lock.unlock() }
    func synchronize(_ descriptor: Int32) -> Int32 {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let found = path.withUnsafeMutableBufferPointer { fcntl(descriptor, F_GETPATH, $0.baseAddress!) } == 0
        lock.lock()
        let fail = armed && found && String(cString: path).hasSuffix("/session-v2.json")
        if fail { armed = false }
        lock.unlock()
        if fail { errno = EIO; return -1 }
        return Darwin.fsync(descriptor)
    }
}

@main struct AccessGateSmoke {
    @MainActor static func main() async throws {
        let base = MacPadEnvironment.testRoot!
        try await importRetry(in: base)
        try await batchGrantRestore(in: base)
        let folder = base.appendingPathComponent("workspace")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("draft.txt")
        try Data("original".utf8).write(to: file)
        let state = AppState(sessionDirectory: base.appendingPathComponent("session"))
        state.workspace.open(folder)
        await state.workspace.waitForLoads()
        state.open(file)
        for _ in 0..<100 where state.active?.url == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        let document = state.active!
        let editor = state.surface(for: document)
        editor.select(NSRange(location: 0, length: 0))
        editor.textView.insertText("free ", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(document.text == "free original")
        state.beginSessionClose()
        precondition(!state.canEditActive && !editor.textView.isEditable)
        let retained = document.text
        editor.textView.insertText("blocked", replacementRange: NSRange(location: NSNotFound, length: 0))
        state.lineOperation(.duplicate)
        state.search = SearchOptions(query: "original", replacement: "blocked")
        state.replace(all: true)
        precondition(document.text == retained)
        let deniedSave = await state.save(document)
        precondition(!deniedSave, "session transition must block overwriting source files")
        do {
            _ = try state.createWorkspaceItem(in: folder, name: "blocked.txt", isDirectory: false)
            preconditionFailure("session transition created a file")
        } catch {}
        let node = state.workspace.root!.children!.first { $0.url.lastPathComponent == "draft.txt" }!
        var trashed = false
        do { _ = try state.trashWorkspaceItem(node, confirm: { _ in true }, trash: { _ in trashed = true }) } catch {}
        precondition(!trashed, "session transition must block the core trash operation")
        let export = base.appendingPathComponent("export.json")
        try state.exportSession(to: export)
        let exported = try SessionService(url: export).load()
        let disk = try Data(contentsOf: file)
        precondition(exported?.documents.contains { $0.text == retained } == true)
        precondition(String(data: disk, encoding: .utf8) == "original")
        state.endSessionClose()
        precondition(state.canEditActive && editor.textView.isEditable, "ending session transition updates the existing native editor permission")
        editor.textView.insertText("again ", replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(document.text != retained, "ending session transition restores the same existing editor")
        let oldDirectory = base.appendingPathComponent("old-version")
        let oldDocument = EditorDocument(text: "older unsaved notes")
        try SessionService(url: oldDirectory.appendingPathComponent("session.json")).save(
            SessionSnapshot(documents: [oldDocument.snapshot()], selectedID: oldDocument.id))
        let oldPreferences = try PropertyListSerialization.data(fromPropertyList: ["fontSize": 21.0, "appearance": "dark"], format: .xml, options: 0)
        try oldPreferences.write(to: oldDirectory.appendingPathComponent("preferences.plist"))
        let liveText = document.text
        let imported = try await state.importSessionBackup(from: oldDirectory)
        precondition(imported == 1 && document.text == liveText, "import preserves existing live drafts")
        let repeated = try await state.importSessionBackup(from: oldDirectory)
        precondition(repeated == 0, "retrying the same import does not duplicate recovered drafts")
        _ = try await state.importSessionBackup(from: oldDirectory, importPreferences: true)
        precondition(state.settings.fontSize == 21, "preferences can be imported after a session-only import")
        let archived = state.recoveryDirectory.appendingPathComponent("session-damaged-test.journal")
        try Data("old diagnostic".utf8).write(to: archived)
        let cleared = try state.clearArchivedRecovery()
        precondition(cleared == 1 && !FileManager.default.fileExists(atPath: archived.path))
        precondition(state.documents.contains { $0.text == "older unsaved notes" } && document.text == liveText)
        print("PASS AppState native edits, source writes and file management revoke while draft export and repurchase remain usable")
    }

    @MainActor private static func importRetry(in base: URL) async throws {
        let failure = ImportCheckpointFailure()
        let state = AppState(sessionDirectory: base.appendingPathComponent("import-retry-session"), createJournal: { directory in
            try SessionJournal(directory: directory, syncFile: failure.synchronize)
        })
        let live = state.active!
        live.text = "newer live text"
        var old = live.snapshot()
        old.text = "older imported text"
        let source = base.appendingPathComponent("retry-source")
        try SessionService(url: source.appendingPathComponent("session.json")).save(SessionSnapshot(documents: [old], selectedID: old.id))
        // Inject at the merged snapshot boundary, independently of added durability barriers.
        let observation = state.$documents.sink { if $0.count == 2 { failure.arm() } }
        defer { observation.cancel() }
        do {
            _ = try await state.importSessionBackup(from: source)
            preconditionFailure("expected post-merge checkpoint failure")
        } catch {}
        precondition(state.documents.count == 2, "failed checkpoint preserves both divergent drafts")
        _ = try await state.importSessionBackup(from: source)
        precondition(state.documents.count == 2, "retry cannot duplicate an already merged imported draft")
    }

    @MainActor private static func batchGrantRestore(in base: URL) async throws {
        let oldRoot = FileAccessService.canonical(base.appendingPathComponent("grant-old"))
        let newRoot = FileAccessService.canonical(base.appendingPathComponent("grant-new"))
        try FileManager.default.createDirectory(at: oldRoot, withIntermediateDirectories: true)
        for name in ["first", "second"] { try Data(name.utf8).write(to: oldRoot.appendingPathComponent(name + ".txt")) }
        var moved = false
        var allowed = true
        let backend = FileBookmarkBackend(create: { Data($0.path.utf8) }, resolve: { data in
            let original = URL(fileURLWithPath: String(decoding: data, as: UTF8.self))
            let resolved = moved && original.path == oldRoot.path ? newRoot : original
            return (resolved, resolved != original)
        }, start: { _ in allowed }, stop: { _ in })
        let store = base.appendingPathComponent("grant-session")
        let grants = FileAccessService(directory: store, backend: backend)
        try grants.remember(oldRoot)
        var seed: AppState? = AppState(sessionDirectory: store, fileAccess: grants)
        seed!.workspace.open(oldRoot)
        await seed!.workspace.waitForLoads()
        for name in ["first", "second"] { seed!.open(oldRoot.appendingPathComponent(name + ".txt")) }
        for _ in 0..<100 where seed!.documents.compactMap(\.url).count != 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(seed!.prepareTermination())
        seed = nil
        try FileManager.default.moveItem(at: oldRoot, to: newRoot)
        moved = true
        let restored = AppState(sessionDirectory: store, fileAccess: grants)
        await restored.workspace.waitForLoads()
        precondition(restored.workspace.root?.url.path == newRoot.path)
        let documents = restored.documents.filter { $0.url != nil }
        precondition(documents.count == 2 && documents.allSatisfy { $0.url!.deletingLastPathComponent().path == newRoot.path },
                     "session restoration remaps every sibling and workspace after a root moves")
        let document = documents.first { $0.url!.lastPathComponent == "first.txt" }!
        document.text = "edits while access is revoked"
        allowed = false
        let denied = await restored.save(document)
        precondition(!denied && document.isDirty)
        allowed = true
        restored.openFromUser(document.url!)
        for _ in 0..<100 where !grants.hasGrant(for: document.url!) { try await Task.sleep(nanoseconds: 10_000_000) }
        let savedDraft = await restored.save(document)
        precondition(savedDraft && !document.isDirty)
        let saved = try Data(contentsOf: newRoot.appendingPathComponent("first.txt"))
        precondition(String(decoding: saved, as: UTF8.self) == document.text, "reauthorization saves the preserved draft at its resolved location")
    }
}
