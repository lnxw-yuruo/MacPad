import AppKit

@main struct WorkspaceStateSmoke {
    @MainActor static func main() async throws {
        let base = MacPadEnvironment.testRoot!
        try await largeFileCommands(in: base)
        let folder = base.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("file.txt")
        try Data("workspace content".utf8).write(to: file)
        let store = base.appendingPathComponent("normal")
        var state: AppState? = AppState(sessionDirectory: store)
        state!.settings.restoreSession = true
        state!.close(state!.active!)
        precondition(state!.prepareTermination())
        state!.workspace.open(folder)
        await state!.workspace.waitForLoads()
        let child = state!.workspace.root!.children!.first { $0.url.lastPathComponent == "sub" }!
        state!.workspace.setExpanded(child, expanded: true)
        await state!.workspace.waitForLoads()
        state!.workspace.sidebarVisible = false
        let workspace = state!.workspace.snapshot!
        state = nil
        var restored: AppState? = AppState(sessionDirectory: store)
        await restored!.workspace.waitForLoads()
        precondition(restored!.documents.isEmpty, "folder-only WAL restore preserves an empty tab list")
        precondition(restored!.workspace.snapshot == workspace, "WAL restores root, expansion and hidden sidebar")
        restored!.open(file)
        restored!.open(file)
        for _ in 0..<100 where restored!.documents.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(restored!.documents.count == 1 && restored!.active?.text == "workspace content")
        restored!.open(file)
        precondition(restored!.documents.count == 1, "tree file actions reuse existing tabs")
        let unicodeFile = folder.appendingPathComponent("unicode.txt")
        let composed = "\u{00e9}target"
        let decomposed = "e\u{0301}target"
        precondition(composed == decomposed && !composed.utf8.elementsEqual(decomposed.utf8))
        try Data(composed.utf8).write(to: unicodeFile)
        restored!.open(unicodeFile)
        for _ in 0..<100 where restored!.active?.url?.lastPathComponent != "unicode.txt" { try await Task.sleep(nanoseconds: 20_000_000) }
        let unicodeDocument = restored!.active!
        restored!.open(unicodeFile, encoding: .utf8)
        unicodeDocument.text = decomposed
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(restored!.documents.contains { $0 === unicodeDocument }, "canonical-equivalent edits during reopen retain the draft")
        precondition(unicodeDocument.text.utf8.elementsEqual(decomposed.utf8) && restored!.error != nil)
        restored!.error = nil
        let surface = restored!.surface(for: unicodeDocument)
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: composed)
        surface.select(NSRange(location: 0, length: 0))
        restored!.search.query = "target"
        restored!.find()
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: decomposed)
        surface.select(NSRange(location: 0, length: 0))
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(surface.textView.selectedRange() == NSRange(location: 0, length: 0), "stale NFC search ranges cannot apply to an NFD draft")
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: composed)
        restored!.countCurrentMatches()
        let pendingCount = restored!.searchFeedback
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: decomposed)
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(restored!.searchFeedback == pendingCount, "counting rejects canonically equivalent changed source bytes")
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: composed)
        restored!.search.replacement = "replacement"
        restored!.replace(all: true)
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: decomposed)
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(unicodeDocument.text.utf8.elementsEqual(decomposed.utf8), "replacement cannot overwrite canonically equivalent source edits")
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: composed)
        surface.select(NSRange(location: 0, length: 0))
        restored!.showFind = true
        restored!.findAllOpen()
        surface.replace(NSRange(location: 0, length: (unicodeDocument.text as NSString).length), with: decomposed)
        surface.select(NSRange(location: 0, length: 0))
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(surface.textView.selectedRange() == NSRange(location: 0, length: 0), "cross-tab search rejects stale normalized-equivalent ranges")
        precondition(restored!.prepareTermination())
        restored = nil
        let checkpoint = AppState(sessionDirectory: store)
        precondition(checkpoint.workspace.snapshot == workspace)
        let fallbackStore = base.appendingPathComponent("emergency")
        var failing: AppState? = AppState(sessionDirectory: fallbackStore, createJournal: { _ in throw CocoaError(.fileWriteNoPermission) })
        failing!.settings.restoreSession = false
        failing!.workspace.restore(workspace)
        let export = base.appendingPathComponent("export.json")
        try failing!.exportSession(to: export)
        precondition(try! SessionService(url: export).load()?.workspace == workspace)
        precondition(failing!.prepareTermination())
        failing = nil
        let recovered = AppState(sessionDirectory: fallbackStore)
        precondition(recovered.workspace.snapshot == workspace, "emergency workspace restores with restore preference disabled")
        precondition(recovered.sessionIssue == nil, "emergency transfers to the normal journal")
        recovered.settings.restoreSession = true
        precondition(recovered.retrySessionSaving())
        let startupStore = base.appendingPathComponent("startup-read-failure")
        var seeded: AppState? = AppState(sessionDirectory: startupStore)
        seeded!.active!.text = "original unsaved draft"
        let originalID = seeded!.active!.id
        seeded!.workspace.restore(workspace)
        precondition(seeded!.prepareTermination())
        seeded = nil
        var denyStartupRead = true
        var startupRetry: AppState? = AppState(sessionDirectory: startupStore, createJournal: { directory in
            if denyStartupRead { throw CocoaError(.fileReadNoPermission) }
            return try SessionJournal(directory: directory)
        })
        precondition(startupRetry!.sessionIssue != nil)
        startupRetry!.active!.text = "new edits while recovery is unavailable"
        let newID = startupRetry!.active!.id
        precondition(!startupRetry!.retrySessionSaving(), "failed retries retain unresolved recovery state")
        denyStartupRead = false
        precondition(startupRetry!.retrySessionSaving())
        precondition(startupRetry!.documents.contains { $0.id == originalID && $0.text == "original unsaved draft" }, "retry must recover existing drafts after a failed startup read")
        precondition(startupRetry!.documents.contains { $0.id == newID && $0.text == "new edits while recovery is unavailable" })
        precondition(startupRetry!.selectedID == newID && startupRetry!.workspace.snapshot == workspace)
        startupRetry!.documents.first { $0.id == originalID }!.text = "recovered document callbacks remain attached"
        startupRetry = nil
        let mergedRestart = AppState(sessionDirectory: startupStore)
        precondition(mergedRestart.documents.contains { $0.id == originalID && $0.text == "recovered document callbacks remain attached" })
        precondition(mergedRestart.documents.contains { $0.id == newID && $0.text == "new edits while recovery is unavailable" })
        precondition(mergedRestart.workspace.snapshot == workspace)
        let partialStore = base.appendingPathComponent("partial-emergency-startup")
        var partialJournal: SessionJournal? = try SessionJournal(directory: partialStore)
        let originalSnapshot = mergedRestart.documents.first { $0.id == originalID }!.snapshot()
        try partialJournal!.replaceSession(SessionSnapshot(documents: [originalSnapshot], selectedID: originalID, workspace: workspace))
        try partialJournal!.checkpoint()
        partialJournal = nil
        var partial: AppState? = AppState(sessionDirectory: partialStore, createJournal: { _ in throw CocoaError(.fileReadNoPermission) })
        partial!.active!.text = "new notes before an unavailable startup recovery can finish"
        let partialID = partial!.active!.id
        let chosenFolder = base.appendingPathComponent("new-workspace")
        try FileManager.default.createDirectory(at: chosenFolder, withIntermediateDirectories: true)
        partial!.workspace.open(chosenFolder)
        await partial!.workspace.waitForLoads()
        let chosenWorkspace = partial!.workspace.snapshot!
        precondition(partial!.prepareTermination(), "partial emergency backup allows exit while journal is unavailable")
        let partialEmergency = SessionService(url: try emergencyURL(in: partialStore))
        precondition(try! partialEmergency.load()?.needsStartupRecoveryMerge == true)
        partial = nil
        var partialRecovered: AppState? = AppState(sessionDirectory: partialStore)
        precondition(partialRecovered!.documents.contains { $0.id == originalID && $0.text == originalSnapshot.text }, "partial emergency recovery retains unseen original drafts")
        precondition(partialRecovered!.documents.contains { $0.id == partialID && $0.text == "new notes before an unavailable startup recovery can finish" })
        precondition(partialRecovered!.selectedID == partialID && partialRecovered!.workspace.snapshot == chosenWorkspace, "live workspace and selection take precedence during recovery merge")
        precondition(partialRecovered!.sessionIssue == nil && (try! partialEmergency.load()) == nil)
        let removedOriginal = partialRecovered!.documents.first { $0.id == originalID }!
        removedOriginal.savedText = removedOriginal.text
        partialRecovered!.close(removedOriginal)
        precondition(partialRecovered!.prepareTermination())
        partialRecovered = nil
        let afterRemoval = AppState(sessionDirectory: partialStore)
        precondition(!afterRemoval.documents.contains { $0.id == originalID }, "a later normal save cannot resurrect a removed recovered draft")
        precondition(afterRemoval.documents.contains { $0.id == partialID } && afterRemoval.workspace.snapshot == chosenWorkspace)
        let fullEmergencyStore = base.appendingPathComponent("full-emergency-empty")
        var oldJournal: SessionJournal? = try SessionJournal(directory: fullEmergencyStore)
        try oldJournal!.replaceSession(SessionSnapshot(documents: [originalSnapshot], selectedID: originalID, workspace: workspace))
        try oldJournal!.checkpoint()
        oldJournal = nil
        try SessionService(url: fullEmergencyStore.appendingPathComponent("session-emergency.json")).save(SessionSnapshot(documents: [], selectedID: nil))
        let intentionallyEmpty = AppState(sessionDirectory: fullEmergencyStore)
        precondition(intentionallyEmpty.documents.isEmpty && intentionallyEmpty.workspace.snapshot == nil, "complete emergency snapshots preserve intentional removals")
        let sameIDStore = base.appendingPathComponent("partial-emergency-same-id")
        var sameIDJournal: SessionJournal? = try SessionJournal(directory: sameIDStore)
        try sameIDJournal!.replaceSession(SessionSnapshot(documents: [originalSnapshot], selectedID: originalID, workspace: workspace))
        try sameIDJournal!.checkpoint()
        sameIDJournal = nil
        var latestOriginal = originalSnapshot
        latestOriginal.text = "newer emergency edits with the original document ID"
        try SessionService(url: sameIDStore.appendingPathComponent("session-emergency.json")).save(SessionSnapshot(documents: [latestOriginal], selectedID: originalID, needsStartupRecoveryMerge: true))
        let sameIDRecovered = AppState(sessionDirectory: sameIDStore)
        precondition(sameIDRecovered.documents.count == 1 && sameIDRecovered.active?.text == latestOriginal.text, "same-ID emergency edits take precedence over older recovered text")
        let failedCheckpointStore = base.appendingPathComponent("merged-checkpoint-failure")
        var checkpointSeed: SessionJournal? = try SessionJournal(directory: failedCheckpointStore)
        try checkpointSeed!.replaceSession(SessionSnapshot(documents: [originalSnapshot], selectedID: originalID, workspace: workspace))
        try checkpointSeed!.checkpoint()
        checkpointSeed = nil
        var denyInitialRead = true
        var denyCheckpoint = true
        var checkpointFailure: AppState? = AppState(sessionDirectory: failedCheckpointStore, createJournal: { directory in
            if denyInitialRead { throw CocoaError(.fileReadNoPermission) }
            return try SessionJournal(directory: directory, syncFile: { descriptor in
                var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                let found = path.withUnsafeMutableBufferPointer { fcntl(descriptor, F_GETPATH, $0.baseAddress!) } == 0
                // Keep snapshot writes failing until the simulated disk recovers.
                if denyCheckpoint && found && String(cString: path).hasSuffix("/session-v2.json") { errno = EIO; return -1 }
                return Darwin.fsync(descriptor)
            })
        })
        checkpointFailure!.active!.text = "edits surviving an unsuccessful merged checkpoint"
        let checkpointLiveID = checkpointFailure!.active!.id
        denyInitialRead = false
        precondition(!checkpointFailure!.retrySessionSaving())
        precondition(checkpointFailure!.sessionIssue != nil && checkpointFailure!.documents.contains { $0.id == originalID })
        let deliberatelyClosed = checkpointFailure!.documents.first { $0.id == originalID }!
        deliberatelyClosed.savedText = deliberatelyClosed.text
        checkpointFailure!.close(deliberatelyClosed)
        precondition(checkpointFailure!.prepareTermination(), "a fully merged emergency remains available after checkpoint failures")
        precondition(!checkpointFailure!.documents.contains { $0.id == originalID }, "repeated checkpoint retries cannot resurrect a removed merged draft")
        let fullMergedEmergencyService = SessionService(url: try emergencyURL(in: failedCheckpointStore))
        let fullMergedEmergency = try fullMergedEmergencyService.load()!
        precondition(fullMergedEmergency.needsStartupRecoveryMerge != true && !fullMergedEmergency.documents.contains { $0.id == originalID }, "known complete memory produces an authoritative emergency snapshot")
        denyCheckpoint = false
        precondition(checkpointFailure!.retrySessionSaving())
        precondition(!checkpointFailure!.documents.contains { $0.id == originalID })
        checkpointFailure = nil
        var staleMain: SessionJournal? = try SessionJournal(directory: failedCheckpointStore)
        try staleMain!.replaceSession(SessionSnapshot(documents: [originalSnapshot], selectedID: originalID, workspace: workspace))
        try staleMain!.checkpoint()
        staleMain = nil
        try SessionService(url: failedCheckpointStore.appendingPathComponent("session-emergency.json")).save(fullMergedEmergency)
        let fullMergedRestart = AppState(sessionDirectory: failedCheckpointStore)
        precondition(!fullMergedRestart.documents.contains { $0.id == originalID } && fullMergedRestart.documents.contains { $0.id == checkpointLiveID }, "a complete post-merge emergency cannot resurrect stale disk membership")
        print("PASS workspace WAL, checkpoint, tab reuse, emergency, retry, export, NFC/NFD guards and failed-startup recovery merges")
    }
    @MainActor private static func largeFileCommands(in base: URL) async throws {
        let file = base.appendingPathComponent("large-routing.txt")
        try Data(repeating: 65, count: 8 * 1024 * 1024 + 1).write(to: file)
        let state = AppState(sessionDirectory: base.appendingPathComponent("large-routing-store"))
        state.open(file)
        for _ in 0..<100 where state.active?.isLargeFile != true { try await Task.sleep(nanoseconds: 10_000_000) }
        let document = state.active!
        var requested: UInt64?
        let observer = NotificationCenter.default.addObserver(forName: Notification.Name("MacPadLargeJump"), object: nil, queue: nil) {
            requested = $0.userInfo?["line"] as? UInt64
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        state.gotoLine = "2"
        state.jump()
        precondition(requested == 2 && document.surface == nil, "global jump must route to the large-file viewer")
        state.open(file, encoding: .utf16LE)
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(state.documents.filter { $0.url?.lastPathComponent == file.lastPathComponent }.count == 1)
        precondition(state.active === document && state.error != nil, "unsupported large-file encoding retains its original tab")
        state.error = nil
        state.open(file, encoding: .utf8)
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(state.documents.filter { $0.url?.lastPathComponent == file.lastPathComponent }.count == 1 && state.error == nil)
    }

    private static func emergencyURL(in directory: URL) throws -> URL {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first {
            $0.lastPathComponent.hasPrefix("session-emergency-") && $0.pathExtension == "json"
        }!
    }

}
