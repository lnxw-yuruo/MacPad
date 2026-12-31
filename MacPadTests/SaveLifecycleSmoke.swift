import AppKit
import Darwin

final class SaveDelayGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    func enable() { lock.lock(); armed = true; lock.unlock() }
    func synchronize(_ descriptor: Int32) -> Int32 {
        lock.lock(); let delay = armed; lock.unlock()
        if delay { precondition(!Thread.isMainThread); usleep(600_000) }
        return Darwin.fsync(descriptor)
    }
}

final class ExternalReadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private let release = DispatchSemaphore(value: 0)
    var hasStarted: Bool { lock.lock(); defer { lock.unlock() }; return started }
    func holdResult() {
        lock.lock(); started = true; lock.unlock()
        precondition(release.wait(timeout: .now() + 3) == .success, "test must release external check")
    }
    func resume() { release.signal() }
}

@main struct SaveLifecycleSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = MacPadEnvironment.testRoot!
        try await externalCheckDelivery(in: root)
        try await externalCheckDuringSave(in: root)
        let unavailable = AppState(sessionDirectory: root.appendingPathComponent("emergency"), createJournal: { _ in throw CocoaError(.fileWriteNoPermission) })
        unavailable.active!.text = "emergency protected draft"
        unavailable.recoveryIOHook = { usleep(550_000) }
        let emergencyQuit = Task { await unavailable.prepareTerminationAsync() }
        try await Task.sleep(nanoseconds: 120_000_000)
        precondition(unavailable.sessionTransition, "emergency fallback must keep editing frozen until persistence completes")
        let countBefore = unavailable.documents.count
        unavailable.newDocument()
        precondition(unavailable.documents.count == countBefore)
        let emergencySaved = await emergencyQuit.value
        precondition(emergencySaved)
        let exportRoot = root.appendingPathComponent("queued-exports")
        let exporting = AppState(sessionDirectory: exportRoot)
        exporting.active!.text = "queued export draft"
        exporting.recoveryIOHook = { usleep(180_000) }
        let destinations = (0..<3).map { root.appendingPathComponent("export-\($0).json") }
        let firstExport = Task { await exporting.exportSessionAsync(to: destinations[0]) }
        try await Task.sleep(nanoseconds: 40_000_000)
        let secondExport = Task { await exporting.exportSessionAsync(to: destinations[1]) }
        let thirdExport = Task { await exporting.exportSessionAsync(to: destinations[2]) }
        let exports = await [firstExport.value, secondExport.value, thirdExport.value]
        precondition(exports.allSatisfy { $0 } && destinations.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "each queued export must write its own destination before reporting success")
        try await movedBookmark(in: root)
        exporting.beginSessionClose()
        precondition(!exporting.canEditActive && !exporting.active!.canEdit())
        let heldSave = await exporting.prepareTerminationAsync()
        precondition(heldSave && exporting.sessionTransition, "delegate close hold must survive the save barrier")
        exporting.endSessionClose()
        precondition(!exporting.sessionTransition && exporting.canEditActive)
        let file = root.appendingPathComponent("source.txt")
        try Data("original".utf8).write(to: file)
        let state = AppState()
        state.open(file)
        for _ in 0..<200 where state.active?.url != file { try await Task.sleep(nanoseconds: 10_000_000) }
        let document = state.active!
        document.text = "save snapshot"
        state.savePreparationHook = { precondition(!Thread.isMainThread); usleep(600_000) }
        let pending = Task { await state.save(document) }
        try await Task.sleep(nanoseconds: 70_000_000)
        precondition(state.savingDocumentIDs.contains(document.id), "save exposes progress without blocking actor")
        state.close(document)
        precondition(state.documents.contains { $0 === document }, "pending save retains source identity")
        document.text = "newer during preparation"
        let rejected = await pending.value
        let oldDisk = try String(contentsOf: file, encoding: .utf8)
        precondition(!rejected && oldDisk == "original", "stale preparation must not write disk")
        state.savePreparationHook = {}
        state.saveCommitHook = { precondition(!Thread.isMainThread); usleep(350_000) }
        let captured = document.text
        let writing = Task { await state.save(document) }
        try await Task.sleep(nanoseconds: 120_000_000)
        document.text = "newer during atomic commit"
        let didWrite = await writing.value
        let savedDisk = try String(contentsOf: file, encoding: .utf8)
        precondition(didWrite && savedDisk == captured && document.savedText == captured && document.isDirty, "saving one snapshot must retain later unsaved edits")
        state.saveCommitHook = {}
        let latest = await state.save(document)
        precondition(latest && !document.isDirty)
        var heartbeat = false
        Task { @MainActor in try? await Task.sleep(nanoseconds: 30_000_000); heartbeat = true }
        let termination = await state.prepareTerminationAsync()
        precondition(termination)
        // This assertion is about explicit async persistence; a fast disk may finish before the timer.
        try await Task.sleep(nanoseconds: 40_000_000)
        precondition(heartbeat)
        let gate = SaveDelayGate()
        let delayedDirectory = root.appendingPathComponent("slow-session")
        let delayed = AppState(sessionDirectory: delayedDirectory, createJournal: { url in
            try SessionJournal(directory: url, durability: .background, syncFile: gate.synchronize)
        })
        let initialFlush = await delayed.retrySessionSavingAsync()
        precondition(initialFlush)
        gate.enable()
        let started = ProcessInfo.processInfo.systemUptime
        delayed.active!.text = "slow disk draft 中文😀"
        precondition(ProcessInfo.processInfo.systemUptime - started < 0.2, "AppState edit must not wait for slow fsync")
        var quitHeartbeat = false
        Task { @MainActor in try? await Task.sleep(nanoseconds: 60_000_000); quitHeartbeat = true }
        let safelyQuit = await delayed.prepareTerminationAsync()
        precondition(safelyQuit && quitHeartbeat, "normal quit must await durability without blocking main actor")
        let copy = root.appendingPathComponent("slow-session-replayed")
        try FileManager.default.copyItem(at: delayedDirectory, to: copy)
        let replayed = try SessionJournal(directory: copy).snapshot
        precondition(replayed.documents.contains { $0.text == "slow disk draft 中文😀" })
        print("PASS asynchronous save progress, close guard, stale preparation, dirty snapshot preservation, slow-fsync edit heartbeat and durable async quit")
    }
    @MainActor private static func movedBookmark(in root: URL) async throws {
        let source = FileAccessService.canonical(root.appendingPathComponent("bookmark-source.txt"))
        let destination = FileAccessService.canonical(root.appendingPathComponent("bookmark-moved.txt"))
        try Data("original".utf8).write(to: source)
        var moved = false
        let backend = FileBookmarkBackend(create: { Data($0.path.utf8) }, resolve: { data in
            let url = URL(fileURLWithPath: String(decoding: data, as: UTF8.self))
            return (moved && url == source ? destination : url, moved && url == source)
        }, start: { _ in true }, stop: { _ in })
        let directory = root.appendingPathComponent("moved-save-session")
        let access = FileAccessService(directory: directory, backend: backend)
        try access.remember(source)
        let state = AppState(sessionDirectory: directory, fileAccess: access)
        state.open(source)
        for _ in 0..<200 where state.active?.url != source { try await Task.sleep(nanoseconds: 10_000_000) }
        let document = state.active!
        document.text = "preserved draft"
        try FileManager.default.moveItem(at: source, to: destination)
        try Data("external edit".utf8).write(to: destination)
        moved = true
        var asked = false
        state.confirmSaveOverwrite = { _ in asked = true; return false }
        let saved = await state.save(document)
        let disk = try Data(contentsOf: destination)
        precondition(!saved && asked && disk == Data("external edit".utf8) && document.isDirty, "moved bookmark must retain overwrite consent and dirty draft")
        precondition(document.url == destination, "cancelling overwrite must retain the refreshed bookmark path for the next save")
        state.confirmSaveOverwrite = { _ in true }
        let retried = await state.save(document)
        precondition(retried && !document.isDirty, "saving again after bookmark refresh must work")
    }

    @MainActor private static func externalCheckDuringSave(in root: URL) async throws {
        let file = root.appendingPathComponent("own-write.txt")
        try Data("baseline".utf8).write(to: file)
        let state = AppState(sessionDirectory: root.appendingPathComponent("own-write-session"))
        state.settings.externalChanges = true
        let document = state.active!
        document.url = file
        document.text = "saving new snapshot"
        // A new/save-as target can be published while its disk baseline is pending.
        document.diskData = nil
        state.savePreparationHook = { usleep(350_000) }
        state.confirmSaveOverwrite = { _ in true }
        let save = Task { await state.save(document) }
        try await Task.sleep(nanoseconds: 60_000_000)
        precondition(state.savingDocumentIDs.contains(document.id))
        state.checkExternalChanges()
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(state.message.isEmpty, "own save must not produce an external-change warning while its baseline is pending")
        let saved = await save.value
        precondition(saved)
        print("PASS own saves do not produce pending-baseline external warnings")
    }

    @MainActor private static func externalCheckDelivery(in root: URL) async throws {
        let file = root.appendingPathComponent("external-check.txt")
        let latest = Data("new saved snapshot".utf8)
        try latest.write(to: file)
        let state = AppState(sessionDirectory: root.appendingPathComponent("external-check-session"))
        state.settings.externalChanges = true
        let document = state.active!
        document.url = file
        document.diskData = Data("previous snapshot".utf8)
        let gate = ExternalReadGate()
        let check = state.checkExternalChanges { url, baseline in
            let changed = try FileSaveService.hasChanged(url, baseline: baseline)
            gate.holdResult()
            return changed
        }
        for _ in 0..<100 where !gate.hasStarted { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(gate.hasStarted)
        // Atomic save finishes after the check read the old baseline, before delivery.
        document.diskData = latest
        gate.resume()
        await check?.value
        precondition(state.message.isEmpty, "external check must discard results for an older saved baseline")
        try Data("genuine external edit".utf8).write(to: file)
        await state.checkExternalChanges()?.value
        precondition(state.message == L("文件已在外部修改。保存前会确认覆盖，也可通过编码菜单重新打开。"), "real external changes must still be reported")
        state.confirmSaveOverwrite = { _ in true }
        document.text = "confirmed saved snapshot"
        let saved = await state.save(document)
        precondition(saved && state.message.isEmpty, "successful save must clear its obsolete external warning")
        let savedData = document.diskData!
        try Data("another external edit".utf8).write(to: file)
        let olderGate = ExternalReadGate()
        let older = state.checkExternalChanges { url, baseline in
            let changed = try FileSaveService.hasChanged(url, baseline: baseline)
            olderGate.holdResult()
            return changed
        }
        for _ in 0..<100 where !olderGate.hasStarted { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(olderGate.hasStarted)
        try savedData.write(to: file)
        await state.checkExternalChanges()?.value
        olderGate.resume()
        await older?.value
        precondition(state.message.isEmpty, "an older check must not overwrite a newer unchanged result")
        state.message = ""
        let failureGate = ExternalReadGate()
        let failing = state.checkExternalChanges { _, _ in
            failureGate.holdResult()
            throw CocoaError(.fileReadNoPermission)
        }
        for _ in 0..<100 where !failureGate.hasStarted { try await Task.sleep(nanoseconds: 5_000_000) }
        precondition(failureGate.hasStarted)
        document.url = root.appendingPathComponent("different-identity.txt")
        document.url = file
        failureGate.resume()
        await failing?.value
        precondition(state.message.isEmpty, "late external-check errors must not survive a path identity change")
        print("PASS external-check stale baseline, request order, path identity, warning clearing and genuine conflict detection")
    }
}
