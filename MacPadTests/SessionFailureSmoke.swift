import AppKit

@main struct SessionFailureSmoke {
    @MainActor static func main() throws {
        try recoveryOrdering()
        try previouslyMergedEmergency()
        try concurrentEmergencyRecovery()
        let state = AppState()
        if CommandLine.arguments.contains("--closed-tab") {
            let removed = state.active!
            let removedSurface = state.surface(for: removed)
            state.newDocument()
            state.close(removed)
            removed.scrollY = 10
            removedSurface.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: -8))
            NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: removedSurface.scrollView.contentView)
            precondition(state.error == nil, "closed-tab callbacks must not open automatic error alerts")
        } else {
            let surface = state.surface(for: state.active!)
            surface.scrollView.contentView.setBoundsOrigin(NSPoint(x: 0, y: -12.5))
            NotificationCenter.default.post(name: NSView.boundsDidChangeNotification, object: surface.scrollView.contentView)
            state.active!.scrollY = -12.5
            precondition(state.error == nil, "native overscroll must not open automatic error alerts")
            precondition(state.prepareTermination(), "overscroll must not prevent quit")
        }
        let live = state.active!
        live.scrollY = .nan
        precondition(live.snapshot().scrollOffset == 0 && state.error == nil)
        let root = MacPadEnvironment.testRoot!
        let staleJournal = try SessionJournal(directory: root.appendingPathComponent("stale-metadata"))
        try staleJournal.position(live.snapshot())
        precondition(staleJournal.snapshot.documents.isEmpty, "late metadata cannot resurrect closed tabs")
        let fallbackDirectory = root.appendingPathComponent("fallback")
        var unavailable: AppState? = AppState(sessionDirectory: fallbackDirectory, createJournal: { _ in throw CocoaError(.fileWriteNoPermission) })
        unavailable!.settings.restoreSession = false
        unavailable!.active!.text = "unsaved 中文 draft"
        unavailable!.active!.selection = NSRange(location: 2, length: 3)
        precondition(unavailable!.sessionIssue != nil && unavailable!.error == nil, "background failure is nonmodal")
        precondition(unavailable!.prepareTermination(), "emergency backup allows normal quit")
        let emergency = SessionService(url: try emergencyURL(in: fallbackDirectory))
        precondition(try! emergency.load()!.documents[0].text == "unsaved 中文 draft")
        unavailable = nil
        let recovered = AppState(sessionDirectory: fallbackDirectory)
        precondition(recovered.active!.text == "unsaved 中文 draft", "emergency draft restored on next launch")
        precondition(recovered.active!.isDirty && recovered.sessionIssue == nil)
        recovered.settings.restoreSession = true
        precondition(try! emergency.load() == nil, "emergency removed after durable transfer")
        var denyWrites = true
        let retryDirectory = root.appendingPathComponent("retry")
        let retry = AppState(sessionDirectory: retryDirectory, createJournal: { directory in
            if denyWrites { throw CocoaError(.fileWriteNoPermission) }
            return try SessionJournal(directory: directory)
        })
        retry.active!.text = "retry preserves current edits"
        denyWrites = false
        precondition(retry.retrySessionSaving() && retry.sessionIssue == nil)
        precondition(retry.active!.text == "retry preserves current edits")
        let blockedDirectory = root.appendingPathComponent("blocked")
        try Data("regular file".utf8).write(to: blockedDirectory)
        let blocked = AppState(sessionDirectory: blockedDirectory)
        blocked.active!.text = "must be exportable"
        precondition(!blocked.prepareTermination(), "all storage failures require an explicit exit choice")
        precondition(blocked.error == nil && blocked.sessionIssue != nil, "quit failure cannot start an automatic modal loop")
        let exportURL = root.appendingPathComponent("manual-export.json")
        try blocked.exportSession(to: exportURL)
        precondition(try! SessionService(url: exportURL).load()!.documents[0].text == "must be exportable")
        print("PASS overscroll, late callbacks, nonmodal failures, emergency quit/recovery and manual export")
    }

    @MainActor private static func recoveryOrdering() throws {
        let directory = MacPadEnvironment.testRoot!.appendingPathComponent("emergency-ordering")
        let first = EditorDocument(text: "primary ordering draft")
        let second = EditorDocument(text: "secondary ordering draft")
        var journal: SessionJournal? = try SessionJournal(directory: directory)
        try journal!.replaceSession(SessionSnapshot(documents: [first.snapshot()], selectedID: first.id))
        try journal!.checkpoint()
        journal = nil
        let partial = directory.appendingPathComponent("session-emergency-older.json")
        let complete = directory.appendingPathComponent("session-emergency-newer.json")
        try SessionService(url: partial).save(SessionSnapshot(documents: [second.snapshot()], selectedID: second.id, needsStartupRecoveryMerge: true))
        try SessionService(url: complete).save(SessionSnapshot(documents: [first.snapshot()], selectedID: first.id))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: partial.path)
        let recovered = AppState(sessionDirectory: directory)
        precondition(recovered.documents.contains { $0.text == first.text })
        precondition(recovered.documents.contains { $0.text == second.text }, "complete recovery cannot discard an older peer emergency")
    }

    @MainActor private static func previouslyMergedEmergency() throws {
        let directory = MacPadEnvironment.testRoot!.appendingPathComponent("previously-merged-emergency")
        let original = EditorDocument(text: "primary text")
        var peer = original.snapshot()
        peer.text = "divergent peer text"
        let peerURL = directory.appendingPathComponent("session-emergency-peer.json")
        try SessionService(url: peerURL).save(SessionSnapshot(documents: [peer], selectedID: peer.id, needsStartupRecoveryMerge: true))
        let source = SessionEmergencyStore.Recovery(url: peerURL, data: try Data(contentsOf: peerURL),
            snapshot: try SessionService(url: peerURL).load()!)
        var copy = peer
        copy.id = UUID()
        try SessionService(url: directory.appendingPathComponent("session-emergency-complete.json")).save(
            SessionSnapshot(documents: [original.snapshot(), copy], selectedID: original.id, importedBackupIDs: [source.identifier]))
        let recovered = AppState(sessionDirectory: directory)
        precondition(recovered.documents.count == 2, "a complete backup must not import an already merged peer twice")

        let liveDirectory = MacPadEnvironment.testRoot!.appendingPathComponent("live-merged-emergency")
        let live = AppState(sessionDirectory: liveDirectory)
        let current = live.active!.snapshot()
        var other = current
        other.text = "other instance text"
        let oldURL = liveDirectory.appendingPathComponent("session-emergency-older.json")
        try SessionService(url: oldURL).save(SessionSnapshot(documents: [other], selectedID: other.id, needsStartupRecoveryMerge: true))
        let oldSource = SessionEmergencyStore.Recovery(url: oldURL, data: try Data(contentsOf: oldURL),
            snapshot: try SessionService(url: oldURL).load()!)
        var mergedCopy = other
        mergedCopy.id = UUID()
        try SessionService(url: liveDirectory.appendingPathComponent("session-emergency-later.json")).save(
            SessionSnapshot(documents: [current, mergedCopy], selectedID: current.id, importedBackupIDs: [oldSource.identifier]))
        precondition(live.retrySessionSaving())
        precondition(live.documents.count == 2, "live retry must merge a batch with consumed peer provenance only once")
    }

    @MainActor private static func concurrentEmergencyRecovery() throws {
        let store = MacPadEnvironment.testRoot!.appendingPathComponent("concurrent-emergency")
        var primary: AppState? = AppState(sessionDirectory: store)
        primary!.active!.text = "primary retained draft"
        var secondary: AppState? = AppState(sessionDirectory: store)
        secondary!.active!.text = "secondary retained draft"
        precondition(secondary!.sessionIssue != nil)
        precondition(secondary!.prepareTermination())
        secondary = nil
        precondition(primary!.prepareTermination())
        primary = nil
        let recovered = AppState(sessionDirectory: store)
        precondition(recovered.documents.contains { $0.text == "primary retained draft" })
        precondition(recovered.documents.contains { $0.text == "secondary retained draft" }, "a writer must preserve another instance's emergency draft")

        let liveStore = MacPadEnvironment.testRoot!.appendingPathComponent("live-emergency-owner")
        var first: AppState? = AppState(sessionDirectory: liveStore)
        first!.active!.text = "first live draft"
        var second: AppState? = AppState(sessionDirectory: liveStore)
        second!.active!.text = "second live draft"
        precondition(second!.prepareTermination())
        let backup = try emergencyURL(in: liveStore)
        precondition(first!.prepareTermination())
        precondition(FileManager.default.fileExists(atPath: backup.path), "a live peer retains ownership of its backup")
        first = nil
        second!.active!.text = "second latest draft"
        precondition(second!.retrySessionSaving())
        second = nil
        let afterRetry = AppState(sessionDirectory: liveStore)
        precondition(afterRetry.documents.contains { $0.text == "first live draft" })
        precondition(afterRetry.documents.contains { $0.text == "second latest draft" })
    }
    private static func emergencyURL(in directory: URL) throws -> URL {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first {
            $0.lastPathComponent.hasPrefix("session-emergency-") && $0.pathExtension == "json"
        }!
    }

}
