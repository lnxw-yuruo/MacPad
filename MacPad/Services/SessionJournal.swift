import Foundation
import CryptoKit
import Darwin

/// Complete checksummed records reach the kernel before edits return. Strict mode
/// additionally syncs each edit; UI mode coalesces durability barriers off main.
/// A single process owns the journal. Recovery never writes source files.
final class SessionJournal: @unchecked Sendable {
    private struct Envelope: Codable {
        let payload: Data
        let checksum: String
        init(_ payload: Data) {
            self.payload = payload
            checksum = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        }
        var valid: Bool { checksum == Envelope(payload).checksum }
    }
    private struct Event: Codable {
        var sequence: UInt64
        var kind: String
        var session: SessionSnapshot?
        var document: DocumentSnapshot?
        var id: UUID?
        var location: Int?
        var length: Int?
        var replacement: String?
        var ids: [UUID]?
        var workspace: WorkspaceSnapshot?
    }
    enum Durability { case strict, background }
    private let durability: Durability
    private let durabilityQueue = DispatchQueue(label: "MacPad.SessionJournal.durability", qos: .utility)
    private var syncScheduled = false
    private var storedDurabilityError: Error?
    private var durabilityErrorHandler: ((Error) -> Void)?
    var durabilityError: Error? {
        lock.lock(); defer { lock.unlock() }
        return storedDurabilityError
    }
    /// Invoked on the durability queue, without the mutation lock held.
    var onDurabilityError: ((Error) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return durabilityErrorHandler }
        set { lock.lock(); defer { lock.unlock() }; durabilityErrorHandler = newValue }
    }
    private let directory: URL
    private let lock = NSRecursiveLock()
    private let syncFile: (Int32) -> Int32
    private var descriptor: Int32 = -1
    private var writeBlocked = false
    private var rollbackFailed = false
    private var recoveryClosed = false
    private var storedSnapshot = SessionSnapshot(documents: [], selectedID: nil)
    var snapshot: SessionSnapshot {
        lock.lock(); defer { lock.unlock() }
        return storedSnapshot
    }
    private(set) var recoveryWarning: String?
    private(set) var hasRecoveredSession = false
    private var sequence: UInt64 = 0

    /// The sync operation is injectable to exercise actual append rollback paths.
    init(directory: URL, durability: Durability = .strict, onDurabilityError: ((Error) -> Void)? = nil, syncFile: @escaping (Int32) -> Int32 = { Darwin.fsync($0) }) throws {
        self.durability = durability
        self.durabilityErrorHandler = onDurabilityError
        self.directory = directory
        self.syncFile = syncFile
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let journal = directory.appendingPathComponent("session.journal")
        descriptor = Darwin.open(journal.path, O_CREAT | O_RDWR | O_APPEND | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw Self.posixError() }
        // Lock before reading snapshots, so compaction cannot race recovery.
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = Self.posixError()
            Darwin.close(descriptor)
            descriptor = -1
            throw error
        }
        do {
            try syncDirectory()
            var loaded: SessionSnapshot?
            for name in ["session-v2.json", "session-v2.backup.json"] {
                let url = directory.appendingPathComponent(name)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                do {
                    let envelope = try JSONDecoder().decode(Envelope.self, from: Data(contentsOf: url))
                    guard envelope.valid else { throw CocoaError(.fileReadCorruptFile) }
                    let candidate = try JSONDecoder().decode(SessionSnapshot.self, from: envelope.payload)
                    try validate(candidate)
                    if loaded == nil || (candidate.sequence ?? 0) > (loaded?.sequence ?? 0) { loaded = candidate }
                } catch {
                    recoveryWarning = "恢复快照校验失败，已尝试备用快照和编辑日志。"
                }
            }
            if loaded == nil {
                do { loaded = try SessionService(url: directory.appendingPathComponent("session.json")).load() }
                catch {
                    // Legacy data stays at its original path for diagnosis.
                    recoveryWarning = "旧恢复快照损坏，原文件已保留，已尝试编辑日志。"
                }
            }
            storedSnapshot = loaded ?? storedSnapshot
            sequence = storedSnapshot.sequence ?? 0
            let reader = try FileHandle(forReadingFrom: journal)
            defer { try? reader.close() }
            // Decode one record at a time. A full-session record can itself be large.
            var pending = Data()
            var scannedBytes = 0
            var validBytes: UInt64 = 0
            var readAny = false
            var stop = false
            while !stop {
                let chunk = try reader.read(upToCount: 65_536) ?? Data()
                if chunk.isEmpty { break }
                readAny = true
                pending.append(chunk)
                while let newline = pending[scannedBytes...].firstIndex(of: 10) {
                    let line = Data(pending[..<newline])
                    do {
                        let envelope = try JSONDecoder().decode(Envelope.self, from: line)
                        guard envelope.valid else { throw CocoaError(.fileReadCorruptFile) }
                        let event = try JSONDecoder().decode(Event.self, from: envelope.payload)
                        if event.sequence > sequence {
                            guard sequence < UInt64.max, event.sequence == sequence + 1 else { throw CocoaError(.fileReadCorruptFile) }
                            var candidate = storedSnapshot
                            try apply(event, to: &candidate)
                            try validate(candidate)
                            storedSnapshot = candidate
                            sequence = event.sequence
                        }
                        validBytes += UInt64(line.count + 1)
                        pending.removeSubrange(...newline)
                        scannedBytes = 0
                    } catch {
                        recoveryWarning = "编辑日志末尾未完整写入，已恢复此前通过校验的内容。"
                        stop = true
                        break
                    }
                }
                scannedBytes = pending.count
            }
            if !pending.isEmpty || stop {
                try preserveJournal()
                // An unavailable baseline cannot be replaced with a new empty session.
                guard loaded != nil || sequence > 0 || !readAny else { throw CocoaError(.fileReadCorruptFile) }
                guard ftruncate(descriptor, off_t(validBytes)) == 0, syncRetryingInterruption(descriptor) == 0 else { throw Self.posixError() }
            }
            try validate(storedSnapshot)
            storedSnapshot.sequence = sequence
            hasRecoveredSession = loaded != nil || sequence > 0
        } catch {
            Darwin.close(descriptor)
            descriptor = -1
            throw error
        }
    }
    /// Transient POSIX interruption is retried before recovery is reported unavailable.
    static func recover(directory: URL, durability: Durability = .strict, onDurabilityError: ((Error) -> Void)? = nil) throws -> SessionJournal {
        while true {
            do { return try SessionJournal(directory: directory, durability: durability, onDurabilityError: onDurabilityError) }
            catch {
                let failure = error as NSError
                let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
                guard cause.domain == NSPOSIXErrorDomain, cause.code == Int(EINTR) else { throw error }
            }
        }
    }
    private func syncRetryingInterruption(_ descriptor: Int32) -> Int32 {
        var result: Int32
        repeat { result = syncFile(descriptor) } while result != 0 && errno == EINTR
        return result
    }
    deinit { if descriptor >= 0 { Darwin.close(descriptor) } }

    func replaceSession(_ value: SessionSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        try append(Event(sequence: nextSequence(), kind: "session", session: value), sync: true)
    }
    /// Existing drafts are owned by edit/upsert events. Reconciliation records
    /// additions and membership without serializing every open document again.
    func reconcile(_ value: SessionSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        try requireWritable()
        try validate(value)
        let existing = Set(storedSnapshot.documents.map(\.id))
        for document in value.documents where !existing.contains(document.id) {
            try upsert(document)
        }
        let desiredIDs = value.documents.map(\.id)
        let unchangedOrder = storedSnapshot.documents.map(\.id) == desiredIDs
        guard !unchangedOrder || storedSnapshot.selectedID != value.selectedID else { return }
        // Appending new tabs naturally establishes their order through upsert.
        // Only removal/reordering needs a complete membership list.
        try append(Event(sequence: nextSequence(), kind: "membership", id: value.selectedID,
                         ids: unchangedOrder ? nil : desiredIDs), sync: true)
    }
    func setWorkspace(_ workspace: WorkspaceSnapshot?) throws {
        lock.lock(); defer { lock.unlock() }
        guard storedSnapshot.workspace != workspace else { return }
        try append(Event(sequence: nextSequence(), kind: "workspace", workspace: workspace), sync: true)
    }
    func select(_ id: UUID?) throws {
        lock.lock(); defer { lock.unlock() }
        try append(Event(sequence: nextSequence(), kind: "selection", id: id), sync: false)
    }
    func edit(_ document: DocumentSnapshot, previousText: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard let existing = storedSnapshot.documents.first(where: { $0.id == document.id }), existing.text.utf8.elementsEqual(previousText.utf8) else {
            try upsert(document)
            return
        }
        let old = previousText as NSString
        let new = document.text as NSString
        var prefix = 0
        while prefix < min(old.length, new.length), old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        if prefix > 0, (isLowSurrogate(old, at: prefix) || isLowSurrogate(new, at: prefix)) { prefix -= 1 }
        var suffix = 0
        while suffix < min(old.length, new.length) - prefix,
              old.character(at: old.length - suffix - 1) == new.character(at: new.length - suffix - 1) { suffix += 1 }
        if suffix > 0, (isLowSurrogate(old, at: old.length - suffix) || isLowSurrogate(new, at: new.length - suffix)) { suffix -= 1 }
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        try append(Event(sequence: nextSequence(), kind: "edit", id: document.id,
                         location: prefix, length: old.length - prefix - suffix, replacement: replacement), sync: true)
    }
    func upsert(_ document: DocumentSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        try append(Event(sequence: nextSequence(), kind: "document", document: document), sync: true)
    }
    func position(_ document: DocumentSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        guard storedSnapshot.documents.contains(where: { $0.id == document.id }) else { return }
        var metadata = document
        metadata.text = ""
        metadata.savedText = nil
        try append(Event(sequence: nextSequence(), kind: "metadata", document: metadata), sync: false)
    }
    /// Blocking durability barrier. Call on a background executor, including at quit.
    func flush() throws {
        try durabilityQueue.sync {
            lock.lock()
            let failure = storedDurabilityError
            let blocked = writeBlocked
            lock.unlock()
            if let failure { throw failure }
            guard !blocked else { throw CocoaError(.fileWriteUnknown) }
            try syncAcknowledgedRecords()
        }
    }

    /// Blocking ownership handoff for recovery. Invoke off main and outside the
    /// durability callback; queued barriers finish before flock is released.
    /// The old object's snapshot remains readable, but it can never write again.
    func closeForRecovery() {
        lock.lock()
        recoveryClosed = true
        writeBlocked = true
        lock.unlock()
        durabilityQueue.sync {
            lock.lock()
            let closingDescriptor = descriptor
            descriptor = -1
            lock.unlock()
            if closingDescriptor >= 0 { Darwin.close(closingDescriptor) }
        }
    }

    /// Explicitly retries a failed background barrier without discarding any WAL.
    /// A failed append rollback is not repairable through this API.
    func retryDurability() throws {
        try durabilityQueue.sync {
            lock.lock()
            let retryable = storedDurabilityError != nil && !rollbackFailed
            let blocked = writeBlocked
            let closed = recoveryClosed
            lock.unlock()
            guard !closed, !blocked || retryable else { throw CocoaError(.fileWriteUnknown) }
            try syncAcknowledgedRecords()
            lock.lock()
            // An append may have failed while this barrier was in progress.
            // Successful fsync alone cannot repair its failed rollback.
            guard !rollbackFailed, !recoveryClosed else {
                lock.unlock()
                throw CocoaError(.fileWriteUnknown)
            }
            storedDurabilityError = nil
            writeBlocked = false
            lock.unlock()
        }
    }

    func checkpoint() throws {
        // Serialize checkpoint publication and WAL barriers, but allow editing
        // throughout snapshot encoding, file writes and slow fsync calls.
        try durabilityQueue.sync {
            lock.lock()
            do { try requireWritable() } catch { lock.unlock(); throw error }
            let captured = storedSnapshot
            let capturedSequence = sequence
            lock.unlock()
            let envelope = Envelope(try JSONEncoder().encode(captured))
            let data = try JSONEncoder().encode(envelope)
            for name in ["session-v2.json", "session-v2.backup.json"] {
                let url = directory.appendingPathComponent(name)
                try data.write(to: url, options: [.atomic])
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                let fd = Darwin.open(url.path, O_RDONLY)
                guard fd >= 0 else { throw Self.posixError() }
                let result = syncRetryingInterruption(fd)
                let error = Self.posixError()
                Darwin.close(fd)
                guard result == 0 else { throw error }
            }
            try syncDirectory()
            lock.lock()
            // A newer edit needs the complete WAL. Keeping its older prefix is
            // safe: replay skips sequences already present in the snapshot.
            if sequence == capturedSequence {
                if ftruncate(descriptor, 0) != 0 {
                    let error = Self.posixError()
                    writeBlocked = true
                    rollbackFailed = true
                    lock.unlock()
                    throw error
                }
            }
            lock.unlock()
            try syncAcknowledgedRecords()
        }
    }

    private func syncAcknowledgedRecords() throws {
        guard syncRetryingInterruption(descriptor) == 0 else {
            let error = Self.posixError()
            lock.lock()
            writeBlocked = true
            storedDurabilityError = error
            let handler = durabilityErrorHandler
            lock.unlock()
            // Never truncate: later complete records may already be acknowledged.
            handler?(error)
            throw error
        }
    }

    /// Called with the mutation lock held. One task coalesces all records
    /// acknowledged before its barrier starts, then schedules any newer edits.
    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        durabilityQueue.async { [self] in
            lock.lock()
            let target = sequence
            let blocked = writeBlocked
            lock.unlock()
            if !blocked { try? syncAcknowledgedRecords() }
            lock.lock()
            syncScheduled = false
            if !writeBlocked, sequence != target { scheduleSync() }
            lock.unlock()
        }
    }
    private func nextSequence() throws -> UInt64 {
        guard sequence < UInt64.max else { throw CocoaError(.fileWriteUnknown) }
        return sequence + 1
    }
    private func requireWritable() throws {
        guard descriptor >= 0, !writeBlocked else {
            throw NSError(domain: "MacPad.SessionJournal", code: 1, userInfo: [NSLocalizedDescriptionKey: "恢复日志写入已停止，请保留当前编辑内容并检查磁盘错误。"])
        }
    }
    private func append(_ event: Event, sync: Bool) throws {
        try requireWritable()
        var candidate = storedSnapshot
        try apply(event, to: &candidate)
        try validate(candidate)
        var data = try JSONEncoder().encode(Envelope(try JSONEncoder().encode(event)))
        data.append(10)
        let offset = lseek(descriptor, 0, SEEK_END)
        guard offset >= 0 else { throw Self.posixError() }
        do {
            try data.withUnsafeBytes { buffer in
                var written = 0
                while written < buffer.count {
                    let count = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: written), buffer.count - written)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw Self.posixError() }
                    written += count
                }
            }
            if sync, durability == .strict, syncRetryingInterruption(descriptor) != 0 { throw Self.posixError() }
        } catch {
            if durability == .background {
                // Remove only this unacknowledged tail before returning. No
                // fsync or quarantine copy may delay the UI failure path.
                let truncated = ftruncate(descriptor, offset) == 0
                writeBlocked = true
                rollbackFailed = !truncated
                storedDurabilityError = error
                durabilityQueue.async { [self] in
                    if !truncated { try? preserveJournal() }
                    do { try syncAcknowledgedRecords() }
                    catch { return } // The barrier already reported its failure.
                    lock.lock()
                    let handler = durabilityErrorHandler
                    lock.unlock()
                    handler?(error)
                }
                throw error
            }
            // Strict callers retain synchronous rollback, including a complete
            // record whose sync failed. Never reuse an ambiguous sequence.
            if ftruncate(descriptor, offset) != 0 || syncRetryingInterruption(descriptor) != 0 {
                writeBlocked = true
                rollbackFailed = true
                try? preserveJournal()
            }
            throw error
        }
        sequence = event.sequence
        candidate.sequence = sequence
        storedSnapshot = candidate
        if durability == .background { scheduleSync() }
    }
    private func apply(_ event: Event, to value: inout SessionSnapshot) throws {
        switch event.kind {
        case "session":
            guard let session = event.session else { throw CocoaError(.fileReadCorruptFile) }
            value = session
        case "selection": value.selectedID = event.id
        case "workspace": value.workspace = event.workspace
        case "membership":
            if let ids = event.ids {
                let existing = Dictionary(uniqueKeysWithValues: value.documents.map { ($0.id, $0) })
                guard Set(ids).count == ids.count, ids.allSatisfy({ existing[$0] != nil }) else { throw CocoaError(.fileReadCorruptFile) }
                value.documents = ids.compactMap { existing[$0] }
            }
            value.selectedID = event.id
        case "document":
            guard let document = event.document else { throw CocoaError(.fileReadCorruptFile) }
            if let index = value.documents.firstIndex(where: { $0.id == document.id }) { value.documents[index] = document }
            else { value.documents.append(document) }
        case "metadata":
            guard var document = event.document, let index = value.documents.firstIndex(where: { $0.id == document.id }) else { throw CocoaError(.fileReadCorruptFile) }
            document.text = value.documents[index].text
            document.savedText = value.documents[index].savedText
            value.documents[index] = document
        case "edit":
            guard let id = event.id, let index = value.documents.firstIndex(where: { $0.id == id }),
                  let location = event.location, let length = event.length, let replacement = event.replacement,
                  location >= 0, length >= 0, location <= (value.documents[index].text as NSString).length,
                  length <= (value.documents[index].text as NSString).length - location else { throw CocoaError(.fileReadCorruptFile) }
            value.documents[index].text = (value.documents[index].text as NSString).replacingCharacters(in: NSRange(location: location, length: length), with: replacement)
        default: throw CocoaError(.fileReadCorruptFile)
        }
    }
    private func preserveJournal() throws {
        let source = directory.appendingPathComponent("session.journal")
        let preserved = directory.appendingPathComponent("session-damaged-\(UUID().uuidString).journal")
        try FileManager.default.copyItem(at: source, to: preserved)
        let fd = Darwin.open(preserved.path, O_RDONLY)
        guard fd >= 0 else { throw Self.posixError() }
        let result = syncRetryingInterruption(fd)
        let error = Self.posixError()
        Darwin.close(fd)
        guard result == 0 else { throw error }
        try syncDirectory()
    }
    private func syncDirectory() throws {
        let fd = Darwin.open(directory.path, O_RDONLY)
        guard fd >= 0 else { throw Self.posixError() }
        let result = syncRetryingInterruption(fd)
        let error = Self.posixError()
        Darwin.close(fd)
        guard result == 0 else { throw error }
    }
    private func isLowSurrogate(_ value: NSString, at index: Int) -> Bool {
        index < value.length && (0xDC00...0xDFFF).contains(value.character(at: index))
    }
    private func validate(_ value: SessionSnapshot) throws {
        if let workspace = value.workspace, !workspace.rootURL.isFileURL { throw CocoaError(.fileReadCorruptFile) }
        guard Set(value.documents.map(\.id)).count == value.documents.count,
              value.documents.allSatisfy({ $0.selectionLocation >= 0 && $0.selectionLength >= 0 && $0.scrollOffset.isFinite && $0.scrollOffset >= 0 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
    private static func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}
