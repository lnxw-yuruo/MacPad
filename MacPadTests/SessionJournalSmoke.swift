import Foundation
import Darwin

@main struct SessionJournalSmoke {
    static func makeDocument(_ text: String = "") -> DocumentSnapshot {
        var document = DocumentSnapshot(id: UUID(), url: nil, text: text, savedText: nil, encoding: .utf8, lineEnding: .lf, hasBOM: false, selectionLocation: 0, selectionLength: 0, scrollOffset: 0)
        document.name = "new 1"
        return document
    }

    static func recover(_ directory: URL) throws -> SessionSnapshot {
        try SessionJournal(directory: directory).snapshot
    }

    static func expectFailure(_ operation: () throws -> Void) {
        var rejected = false
        do { try operation() } catch { rejected = true }
        precondition(rejected, "Operation must reject the injected failure")
    }

    static func checkPartialWrite(_ directory: URL) throws {
        let journal = try SessionJournal(directory: directory)
        var document = makeDocument("acknowledged")
        try journal.upsert(document)
        let file = directory.appendingPathComponent("session.journal")
        let before = try Data(contentsOf: file)
        var originalLimit = rlimit()
        precondition(getrlimit(RLIMIT_FSIZE, &originalLimit) == 0)
        var limited = rlimit(rlim_cur: rlim_t(before.count + 64), rlim_max: originalLimit.rlim_max)
        signal(SIGXFSZ, SIG_IGN)
        precondition(setrlimit(RLIMIT_FSIZE, &limited) == 0)
        document.text = String(repeating: "unacknowledged", count: 1000)
        expectFailure { try journal.upsert(document) }
        precondition(setrlimit(RLIMIT_FSIZE, &originalLimit) == 0)
        let after = try Data(contentsOf: file)
        precondition(after == before, "Partial failed write must be removed")
        precondition(journal.snapshot.documents[0].text == "acknowledged")
        document.text = "retry acknowledged"
        try journal.upsert(document)
        print("PASS partial write rollback and retry")
    }

    static func checkCheckpointConcurrency() throws {
        for mode: SessionJournal.Durability in [.strict, .background] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-checkpoint-concurrency-\(UUID().uuidString)")
            func writeWhileCheckpointing() throws {
                let gate = SyncGate()
                let journal = try SessionJournal(directory: directory, durability: mode, syncFile: gate.sync)
                var document = makeDocument("before checkpoint")
                try journal.upsert(document)
                try journal.flush()
                gate.arm()
                let checkpoints = DispatchQueue(label: "test.checkpoint")
                let edits = DispatchQueue(label: "test.edit")
                let checkpointDone = DispatchSemaphore(value: 0)
                checkpoints.async {
                    do { try journal.checkpoint() } catch { preconditionFailure("checkpoint: \(error)") }
                    checkpointDone.signal()
                }
                precondition(gate.entered.wait(timeout: .now() + 3) == .success)
                document.text = "edit during checkpoint"
                let editDone = DispatchSemaphore(value: 0)
                let updated = document
                edits.async {
                    do { try journal.upsert(updated) } catch { preconditionFailure("edit: \(error)") }
                    editDone.signal()
                }
                let responsive = editDone.wait(timeout: .now() + 0.2) == .success
                gate.release.signal()
                precondition(checkpointDone.wait(timeout: .now() + 3) == .success)
                precondition(responsive, "Checkpoint sync must not hold the mutation lock")
                checkpoints.sync {}; edits.sync {}
                try journal.flush()
                precondition(journal.snapshot.documents[0].text == document.text)
            }
            try writeWhileCheckpointing()
            precondition(tryRecoveredText(directory) == "edit during checkpoint", "Checkpoint must retain newer WAL records for replay")
        }
        print("PASS strict/background checkpoint permits editing and replays newer WAL records")
    }

    /// Injection control is synchronized because journal barriers run off main.
    final class SyncGate: @unchecked Sendable {
        let lock = NSLock()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        var blockNext = false
        var failures = 0
        var failureDelay: useconds_t = 0
        func failNext(delay: useconds_t = 0) {
            lock.lock(); failures += 1; failureDelay = delay; lock.unlock()
        }
        var interruptions = 0
        func interruptNext(_ count: Int) {
            lock.lock(); interruptions = count; lock.unlock()
        }
        var failBlocked = false
        func arm(fail: Bool = false) {
            lock.lock(); blockNext = true; failBlocked = fail; lock.unlock()
        }
        func sync(_ fd: Int32) -> Int32 {
            lock.lock()
            if interruptions > 0 {
                interruptions -= 1
                lock.unlock()
                errno = EINTR
                return -1
            }
            if failures > 0 {
                failures -= 1
                let delay = failureDelay
                lock.unlock()
                if delay > 0 { usleep(delay) }
                errno = EIO
                return -1
            }
            let block = blockNext
            let fail = failBlocked
            blockNext = false
            lock.unlock()
            if block {
                entered.signal()
                precondition(release.wait(timeout: .now() + 10) == .success, "sync gate timed out")
                if fail { errno = EIO; return -1 }
            }
            return fsync(fd)
        }
    }

    static func tryRecoveredText(_ directory: URL) -> String? {
        do { return try recover(directory).documents.first?.text }
        catch { preconditionFailure("recovery: \(error)") }
    }

    static func checkBackgroundDurability() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-background-sync-\(UUID().uuidString)")
        let gate = SyncGate()
        var journal: SessionJournal? = try SessionJournal(directory: directory, durability: .background, syncFile: gate.sync)
        var document = makeDocument("kernel acknowledged")
        gate.interruptNext(3)
        gate.arm()
        let start = Date()
        try journal!.upsert(document)
        precondition(Date().timeIntervalSince(start) < 0.2, "Background edit must not wait for fsync")
        precondition(gate.entered.wait(timeout: .now() + 3) == .success)
        let editStart = Date()
        for number in 1...20 {
            let previous = document.text
            document.text = "later acknowledged \(number)"
            try journal!.edit(document, previousText: previous)
        }
        precondition(Date().timeIntervalSince(editStart) < 0.2, "In-flight fsync must not block later edits")
        let flushDone = DispatchSemaphore(value: 0)
        let flushingJournal = journal!
        DispatchQueue.global().async {
            do { try flushingJournal.flush() } catch { preconditionFailure("flush: \(error)") }
            flushDone.signal()
        }
        precondition(flushDone.wait(timeout: .now() + 0.1) == .timedOut, "Flush must wait for the pending barrier")
        gate.release.signal()
        precondition(flushDone.wait(timeout: .now() + 3) == .success)
        precondition(journal!.snapshot.documents[0].text == document.text)

        let failureGate = SyncGate()
        let failedDirectory = directory.appendingPathComponent("failure")
        let callback = DispatchSemaphore(value: 0)
        var failing: SessionJournal? = try SessionJournal(directory: failedDirectory, durability: .background, syncFile: failureGate.sync)
        // Reenter snapshot from the callback; a held mutation lock would deadlock.
        weak var weakFailing = failing
        failing!.onDurabilityError = { _ in
            let readDone = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                precondition(weakFailing?.snapshot.documents[0].text == "later complete record")
                readDone.signal()
            }
            precondition(readDone.wait(timeout: .now() + 3) == .success, "Failure callback must run outside the mutation lock")
            callback.signal()
        }
        failureGate.arm(fail: true)
        try failing!.upsert(document)
        precondition(failureGate.entered.wait(timeout: .now() + 3) == .success)
        document.text = "later complete record"
        try failing!.upsert(document)
        let file = failedDirectory.appendingPathComponent("session.journal")
        let acknowledgedBytes = try Data(contentsOf: file)
        failureGate.release.signal()
        precondition(callback.wait(timeout: .now() + 3) == .success)
        precondition(failing!.durabilityError != nil)
        expectFailure { try failing!.upsert(makeDocument("must be blocked")) }
        expectFailure { try failing!.flush() }
        let afterFailure = try Data(contentsOf: file)
        precondition(afterFailure == acknowledgedBytes, "Async failure must preserve every acknowledged record")
        let recoveryCopy = directory.appendingPathComponent("failed-barrier-replay")
        try FileManager.default.createDirectory(at: recoveryCopy, withIntermediateDirectories: true)
        try acknowledgedBytes.write(to: recoveryCopy.appendingPathComponent("session.journal"))
        precondition(tryRecoveredText(recoveryCopy) == "later complete record", "Failed barrier WAL must replay all acknowledged records before retry")
        failureGate.interruptNext(2)
        try failing!.retryDurability()
        precondition(failing!.durabilityError == nil)
        try failing!.upsert(document)
        try failing!.flush()
        failing = nil
        let recovered = try recover(failedDirectory)
        precondition(recovered.documents[0].text == "later complete record")
        journal = nil
        print("PASS background WAL fast edits, flush barrier, reentrant failure callback, preserved later records and retry")
    }

    static func checkBackgroundRollbackFailure(_ directory: URL) throws {
        let gate = SyncGate()
        let failed = DispatchSemaphore(value: 0)
        let journal = try SessionJournal(directory: directory, durability: .background,
                                         onDurabilityError: { _ in failed.signal() }, syncFile: gate.sync)
        var document = makeDocument("acknowledged before rollback failure")
        gate.arm(fail: true)
        try journal.upsert(document)
        precondition(gate.entered.wait(timeout: .now() + 3) == .success)
        let file = directory.appendingPathComponent("session.journal")
        let before = try Data(contentsOf: file)
        var original = rlimit()
        precondition(getrlimit(RLIMIT_FSIZE, &original) == 0)
        var limited = rlimit(rlim_cur: rlim_t(before.count + 64), rlim_max: original.rlim_max)
        signal(SIGXFSZ, SIG_IGN)
        precondition(setrlimit(RLIMIT_FSIZE, &limited) == 0)
        gate.failNext(delay: 600_000) // A rollback barrier must never run in the caller.
        document.text = String(repeating: "partial append", count: 1000)
        let start = Date()
        expectFailure { try journal.upsert(document) }
        let elapsed = Date().timeIntervalSince(start)
        precondition(setrlimit(RLIMIT_FSIZE, &original) == 0)
        precondition(elapsed < 0.2, "Background partial-write rollback must not wait for injected 600ms sync")
        let after = try Data(contentsOf: file)
        precondition(after == before, "Failed partial record must be truncated before returning")
        expectFailure { try journal.upsert(document) }
        gate.release.signal() // Now the older async barrier reports its failure.
        precondition(failed.wait(timeout: .now() + 3) == .success)
        precondition(journal.snapshot.documents[0].text == "acknowledged before rollback failure")
        try journal.retryDurability()
        precondition(journal.durabilityError == nil)
        try journal.flush()
        print("PASS background partial-write rollback returns before slow sync, preserves WAL, blocks writes and retries")
    }

    static func checkCloseForRecovery() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-close-recovery-\(UUID().uuidString)")
        let gate = SyncGate()
        let journal = try SessionJournal(directory: directory, durability: .background, syncFile: gate.sync)
        let document = makeDocument("acknowledged before close")
        gate.arm()
        try journal.upsert(document)
        precondition(gate.entered.wait(timeout: .now() + 3) == .success)
        let closing = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            closing.signal()
            journal.closeForRecovery()
            closed.signal()
        }
        precondition(closing.wait(timeout: .now() + 3) == .success)
        precondition(closed.wait(timeout: .now() + 0.1) == .timedOut, "Close must drain in-flight durability work")
        expectFailure { try journal.upsert(makeDocument("must be rejected while closing")) }
        gate.release.signal()
        precondition(closed.wait(timeout: .now() + 3) == .success)
        expectFailure { try journal.upsert(makeDocument("closed writer")) }
        expectFailure { try journal.retryDurability() }
        let tail = try FileHandle(forWritingTo: directory.appendingPathComponent("session.journal"))
        try tail.seekToEnd()
        try tail.write(contentsOf: Data("{unrecoverable-partial-tail".utf8))
        try tail.close()
        let replacement = try SessionJournal(directory: directory)
        precondition(replacement.snapshot.documents[0].text == document.text)
        try replacement.upsert(document)
        precondition(journal.snapshot.documents[0].text == document.text)
        journal.closeForRecovery() // Idempotent even while a replacement owns flock.
        print("PASS close drains durability, stops writes and releases recovery ownership while old object remains alive")
    }

    static func main() throws {
        alarm(60) // Bound every standalone run and subprocess fault probe.
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--background-rollback-writer" {
            try checkBackgroundRollbackFailure(URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--partial-writer" {
            try checkPartialWrite(URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.count == 3, ["--writer", "--buffered-writer"].contains(CommandLine.arguments[1]) {
            let directory = URL(fileURLWithPath: CommandLine.arguments[2])
            let buffered = CommandLine.arguments[1] == "--buffered-writer"
            let gate = SyncGate()
            let journal = try SessionJournal(directory: directory, durability: buffered ? .background : .strict, syncFile: gate.sync)
            if buffered { gate.arm() }
            var document = makeDocument()
            try journal.replaceSession(SessionSnapshot(documents: [document], selectedID: document.id))
            document.text = "SIGKILL 中文 👩🏽‍💻\nlatest draft"
            try journal.edit(document, previousText: "")
            document.selectionLocation = 8
            document.selectionLength = 2
            document.scrollOffset = 123.5
            try journal.position(document)
            FileHandle.standardOutput.write(Data("READY\n".utf8))
            withExtendedLifetime(journal) { while true { pause() } }
            return
        }
        try checkCloseForRecovery()
        try checkBackgroundDurability()
        try checkCheckpointConcurrency()
        let interruptedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-interrupted-sync-\(UUID().uuidString)")
        var interruptions = 3
        let interrupted = try SessionJournal(directory: interruptedRoot, syncFile: { descriptor in
            if interruptions > 0 { interruptions -= 1; errno = EINTR; return -1 }
            return fsync(descriptor)
        })
        interruptions = 2
        try interrupted.upsert(makeDocument("interrupted sync draft"))
        precondition(interrupted.snapshot.documents[0].text == "interrupted sync draft")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-journal-\(UUID().uuidString)")
        var document = makeDocument()
        var store: SessionJournal? = try SessionJournal(directory: root)
        try store!.replaceSession(SessionSnapshot(documents: [document], selectedID: document.id))
        var secondWriterRejected = false
        do { _ = try SessionJournal(directory: root) } catch { secondWriterRejected = true }
        precondition(secondWriterRejected, "Only one writer may own a journal directory")
        document.text = "中文 👩🏽‍💻\n草稿"
        try store!.edit(document, previousText: "")
        document.selectionLocation = 3
        document.selectionLength = 4
        try store!.position(document)
        store = nil
        var recovered = try recover(root)
        precondition(recovered.documents[0].text == document.text)
        precondition(recovered.documents[0].selectionLocation == 3)
        precondition(recovered.documents[0].savedText == nil)
        store = try SessionJournal(directory: root)
        let old = document.text
        document.text = "中文 👨🏽‍💻\n草稿!"
        try store!.edit(document, previousText: old)
        try store!.checkpoint()
        store = nil
        recovered = try recover(root)
        precondition(recovered.documents[0].text == document.text)
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent("session.journal"))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{torn-record".utf8))
        try handle.close()
        recovered = try recover(root)
        precondition(recovered.documents[0].text == document.text)
        try Data("broken snapshot".utf8).write(to: root.appendingPathComponent("session-v2.json"))
        recovered = try recover(root)
        precondition(recovered.documents[0].text == document.text && recovered.documents[0].name == "new 1")

        let fallback = root.appendingPathComponent("fallback")
        store = try SessionJournal(directory: fallback)
        try store!.replaceSession(SessionSnapshot(documents: [document], selectedID: document.id))
        store = nil
        for name in ["session.json", "session-v2.json", "session-v2.backup.json"] {
            try Data("corrupt".utf8).write(to: fallback.appendingPathComponent(name))
        }
        recovered = try recover(fallback)
        precondition(recovered.documents[0].text == document.text, "Intact full-session WAL survives corrupt primary, backup and legacy snapshots")
        precondition(FileManager.default.fileExists(atPath: fallback.appendingPathComponent("session.json").path))

        let membershipDirectory = root.appendingPathComponent("membership")
        store = try SessionJournal(directory: membershipDirectory)
        let first = makeDocument("retained draft")
        let second = makeDocument("second draft")
        var membership = SessionSnapshot(documents: [first, second], selectedID: second.id)
        try store!.reconcile(membership)
        precondition(store!.snapshot.documents.count == 2, "Reconcile must add new documents")
        membership.documents[0].text = "stale payload must not overwrite retained draft"
        membership.documents.reverse()
        membership.selectedID = first.id
        try store!.reconcile(membership)
        precondition(store!.snapshot.documents.map(\.id) == [second.id, first.id])
        precondition(store!.snapshot.documents[1].text == "retained draft")
        membership.documents.removeFirst()
        try store!.reconcile(membership)
        store = nil
        recovered = try recover(membershipDirectory)
        precondition(recovered.documents.map(\.id) == [first.id] && recovered.selectedID == first.id)
        precondition(recovered.documents[0].text == "retained draft")

        let manyTabsDirectory = root.appendingPathComponent("many-tabs")
        store = try SessionJournal(directory: manyTabsDirectory)
        var manyTabs = SessionSnapshot(documents: [], selectedID: nil)
        for index in 1...1000 {
            var blank = makeDocument()
            blank.name = "new \(index)"
            manyTabs.documents.append(blank)
            manyTabs.selectedID = blank.id
            try store!.reconcile(manyTabs)
        }
        let journalSize = try Data(contentsOf: manyTabsDirectory.appendingPathComponent("session.journal")).count
        precondition(journalSize < 2 * 1024 * 1024, "Appending tabs must avoid quadratic full-session records")
        store = nil
        recovered = try recover(manyTabsDirectory)
        precondition(recovered.documents.count == 1000)
        precondition(recovered.documents.first?.name == "new 1" && recovered.documents.last?.name == "new 1000")
        precondition(recovered.selectedID == manyTabs.selectedID)
        print("PASS 1000 blank tabs recovered; journal \(journalSize) bytes")

        let failures = root.appendingPathComponent("failures")
        var syncFailuresRemaining = 0
        store = try SessionJournal(directory: failures, syncFile: { descriptor in
            if syncFailuresRemaining > 0 {
                syncFailuresRemaining -= 1
                errno = EIO
                return -1
            }
            return fsync(descriptor)
        })
        try store!.upsert(document)
        let failureFile = failures.appendingPathComponent("session.journal")
        let originalBytes = try Data(contentsOf: failureFile)
        var invalid = document
        invalid.selectionLocation = -1
        expectFailure { try store!.upsert(invalid) }
        try store!.position(makeDocument("late callback from a closed document"))
        let afterInvalid = try Data(contentsOf: failureFile)
        precondition(afterInvalid == originalBytes, "Invalid candidates must never enter the WAL")
        let lastAcknowledged = document.text
        document.text = "failed full record"
        syncFailuresRemaining = 1
        expectFailure { try store!.upsert(document) }
        let afterFailedSync = try Data(contentsOf: failureFile)
        precondition(afterFailedSync == originalBytes && store!.snapshot.documents[0].text == lastAcknowledged)
        document.text = "successful retry"
        try store!.upsert(document)
        store = nil
        recovered = try recover(failures)
        precondition(recovered.documents[0].text == "successful retry", "Retry must use an unambiguous sequence")

        syncFailuresRemaining = 0
        store = try SessionJournal(directory: failures, syncFile: { descriptor in
            if syncFailuresRemaining > 0 {
                syncFailuresRemaining -= 1
                errno = EIO
                return -1
            }
            return fsync(descriptor)
        })
        syncFailuresRemaining = 2
        document.text = "blocked edit"
        expectFailure { try store!.upsert(document) }
        expectFailure { try store!.upsert(document) }
        expectFailure { try store!.checkpoint() }
        expectFailure { try store!.retryDurability() }
        precondition(store!.snapshot.documents[0].text == "successful retry")
        let preserved = try FileManager.default.contentsOfDirectory(atPath: failures.path)
        precondition(preserved.contains(where: { $0.hasPrefix("session-damaged-") }), "Failed rollback must quarantine journal data")
        store = nil
        recovered = try recover(failures)
        precondition(recovered.documents[0].text == "successful retry")

        for writerMode in ["--partial-writer", "--background-rollback-writer"] {
            let partialDirectory = root.appendingPathComponent(writerMode)
            let partial = Process()
            partial.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            partial.arguments = [writerMode, partialDirectory.path]
            try partial.run()
            partial.waitUntilExit()
            precondition(partial.terminationReason == .exit && partial.terminationStatus == 0)
            recovered = try recover(partialDirectory)
            precondition(recovered.documents[0].text == (writerMode == "--partial-writer" ? "retry acknowledged" : "acknowledged before rollback failure"))
        }
        for mode in ["--writer", "--buffered-writer"] {
            let killedDirectory = root.appendingPathComponent(mode)
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = [mode, killedDirectory.path]
            let ready = Pipe()
            child.standardOutput = ready
            try child.run()
            let greeting = try ready.fileHandleForReading.read(upToCount: 6)
            precondition(greeting == Data("READY\n".utf8), "Writer must acknowledge completed persistence")
            precondition(kill(child.processIdentifier, SIGKILL) == 0)
            child.waitUntilExit()
            precondition(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
            recovered = try recover(killedDirectory)
            precondition(recovered.documents[0].text == "SIGKILL 中文 👩🏽‍💻\nlatest draft")
            precondition(recovered.documents[0].selectionLocation == 8 && recovered.documents[0].selectionLength == 2 && recovered.documents[0].scrollOffset == 123.5)
            precondition(!FileManager.default.fileExists(atPath: killedDirectory.appendingPathComponent("session-v2.json").path), "SIGKILL test must recover without checkpoint")
        }
        print("PASS journal single writer, Unicode delta, positions, checkpoint, torn suffix, corrupt snapshots, candidate validation, partial write, sync failure rollback, write blocking and subprocess SIGKILL recovery")
    }
}
