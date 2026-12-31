import AppKit
import Combine

/// A comparison owns snapshots and document identities; AppState remains the sole draft authority.
@MainActor final class FileComparisonModel: ObservableObject {
    @Published var leftID: UUID? { willSet { if newValue != leftID { leftDocument?.finishExternalComposition?() } } didSet { if oldValue != leftID { sourceChanged() } } }
    @Published var rightID: UUID? { willSet { if newValue != rightID { rightDocument?.finishExternalComposition?() } } didSet { if oldValue != rightID { sourceChanged() } } }
    @Published private(set) var documents: [EditorDocument] = []
    @Published private(set) var result: FileComparisonResult?
    @Published private(set) var isComputing = false
    @Published private(set) var selectedHunk: Int?
    // Resolve application messages when read so switching languages preserves
    // the comparison snapshot, selection and any active source editor.
    @Published private var statusMessage: () -> String = { "" }
    var status: String { statusMessage() }
    @Published private(set) var navigationID = 0
    @Published private(set) var targetRow: Int?
    let settings: EditorSettings
    private weak var state: AppState?
    private var observations: [AnyCancellable] = []
    private var documentObservations: [AnyCancellable] = []
    private var generation = 0
    private var stopped = false
    private var task: Task<Void, Never>?
    private var work: Task<FileComparisonResult, Error>?
    private var snapshotIDs: (UUID, UUID)?
    private var resultGeneration: Int?
    private var preferredHunk: Int?
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var suppressInputReveal = false
    private var lastUndoDocumentID: UUID?
    private var pendingFile: (url: URL, side: FileComparisonSide)?

    init(state: AppState, settings: EditorSettings) {
        self.state = state
        self.settings = settings
        self.leftID = nil
        self.rightID = nil
        bindDocuments()
        observations.append(state.$documents.dropFirst().sink { [weak self] _ in
            // @Published emits before assignment. Reject current ranges immediately, then read membership next turn.
            self?.invalidate(cancelPendingFile: false)
            Task { @MainActor [weak self] in
                guard let self, !self.stopped else { return }
                self.bindDocuments()
                self.resolvePendingFile()
            }
        })
        observations.append(settings.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.objectWillChange.send() }
        })
        observations.append(state.$sessionTransition.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.objectWillChange.send() }
        })
        observations.append(state.$error.dropFirst().sink { [weak self] failure in
            guard let self, self.pendingFile != nil, let failure else { return }
            self.invalidate(cancelPendingFile: true)
            self.task?.cancel()
            self.task = nil
            self.finishWithoutResult { failure }
        })
        refresh()
    }

    deinit { task?.cancel(); work?.cancel() }

    /// Changes only when source content, identity, or membership invalidates the comparison.
    var comparisonRevision: Int { generation }
    var leftDocument: EditorDocument? { document(.left) }
    var rightDocument: EditorDocument? { document(.right) }
    var canMergeLeft: Bool { canMerge(into: .left) }
    var canMergeRight: Bool { canMerge(into: .right) }
    var canUndoLeft: Bool { undoManager(.left)?.canUndo == true }
    var canUndoRight: Bool { undoManager(.right)?.canUndo == true }
    var activeUndoManager: UndoManager? {
        guard !stopped, let state, !state.sessionTransition,
              let target = state.documents.first(where: { $0.id == lastUndoDocumentID }),
              target.canEdit(), !target.isLargeFile, target.externalCompositionOwner == nil, target.surface?.textView.hasMarkedText() != true else { return nil }
        return target.surface?.textView.undoManager
    }

    private func document(_ side: FileComparisonSide) -> EditorDocument? {
        let id = side == .left ? leftID : rightID
        return state?.documents.first { $0.id == id }
    }

    private func canMutate(_ side: FileComparisonSide) -> Bool {
        guard !stopped, let state, !state.sessionTransition, let target = document(side), target.canEdit(), !target.isLargeFile, target.externalCompositionOwner == nil else { return false }
        return target.surface?.textView.hasMarkedText() != true
    }

    func canEditSource(_ side: FileComparisonSide, documentID: UUID, owner: UUID? = nil) -> Bool {
        guard !stopped, let state, !state.sessionTransition, let target = document(side), target.id == documentID,
              target.canEdit(), !target.isLargeFile,
              target.externalCompositionOwner == nil || target.externalCompositionOwner == owner,
              target.surface?.textView.hasMarkedText() != true else { return false }
        return true
    }

    @discardableResult
    func replaceSourceText(_ side: FileComparisonSide, documentID: UUID, expectedText: String, newText: String,
                           selection: NSRange, owner: UUID? = nil) -> Bool {
        guard canEditSource(side, documentID: documentID, owner: owner), let target = document(side), let state,
              target.text.utf8.elementsEqual(expectedText.utf8) else { return false }
        let surface = state.surface(for: target)
        let previousSuppress = suppressInputReveal
        suppressInputReveal = suppressInputReveal || !expectedText.utf8.elementsEqual(newText.utf8)
        guard surface.replaceExternalText(expected: expectedText, text: newText, selection: selection, owner: owner) else {
            suppressInputReveal = previousSuppress
            return false
        }
        lastUndoDocumentID = documentID
        return true
    }

    func focusInput(_ side: FileComparisonSide, documentID: UUID) {
        guard !stopped, let target = document(side), target.id == documentID else { return }
        state?.selectedID = documentID
        lastUndoDocumentID = documentID
    }

    func selectInputRange(_ side: FileComparisonSide, documentID: UUID, range: NSRange, owner: UUID? = nil) {
        guard canEditSource(side, documentID: documentID, owner: owner), let target = document(side), let state,
              range.location >= 0, range.location <= target.text.utf16.count,
              range.length >= 0, range.length <= target.text.utf16.count - range.location else { return }
        let surface = state.surface(for: target)
        guard surface.textView.string.utf8.elementsEqual(target.text.utf8) else { return }
        surface.textView.setSelectedRange(range)
    }

    func inputUndoManager(_ side: FileComparisonSide, documentID: UUID) -> UndoManager? {
        guard canEditSource(side, documentID: documentID), let target = document(side), let state else { return nil }
        return state.surface(for: target).textView.undoManager
    }

    @discardableResult
    func beginInputComposition(_ side: FileComparisonSide, documentID: UUID, owner: UUID, finish: @escaping () -> Void) -> Bool {
        guard canEditSource(side, documentID: documentID), let target = document(side), let state else { return false }
        focusInput(side, documentID: documentID)
        let began = state.surface(for: target).beginExternalComposition(owner: owner, finish: finish)
        if began { objectWillChange.send() }
        return began
    }

    func endInputComposition(documentID: UUID, owner: UUID) {
        // Finishing must also work after permission revocation or a source switch.
        guard let target = state?.documents.first(where: { $0.id == documentID }) else { return }
        target.surface?.endExternalComposition(owner: owner)
        objectWillChange.send()
    }

    private var snapshotIsCurrent: Bool {
        // Source and membership publishers invalidate synchronously. Full byte checks belong at
        // worker commit and actual application, never in frequently queried UI permissions.
        guard !stopped, !isComputing, result != nil, resultGeneration == generation, let snapshotIDs,
              snapshotIDs.0 == leftID, snapshotIDs.1 == rightID,
              let left = leftDocument, let right = rightDocument,
              left.id != right.id, !left.isLargeFile, !right.isLargeFile else { return false }
        return true
    }

    private func canMerge(into side: FileComparisonSide) -> Bool {
        snapshotIsCurrent && result?.hunks.isEmpty == false && canMutate(side)
    }

    private func undoManager(_ side: FileComparisonSide) -> UndoManager? {
        guard canMutate(side), let target = document(side) else { return nil }
        return target.surface?.textView.undoManager
    }

    private func bindDocuments() {
        guard let state, !stopped else { return }
        documents = state.documents
        documentObservations.removeAll()
        for document in documents {
            let id = document.id
            documentObservations.append(document.$text.dropFirst().sink { [weak self] _ in
                guard let self, self.leftID == id || self.rightID == id else { return }
                self.invalidate(cancelPendingFile: true)
            })
            documentObservations.append(document.$isLargeFile.dropFirst().sink { [weak self] _ in
                guard let self, self.leftID == id || self.rightID == id else { return }
                self.invalidate(cancelPendingFile: true)
            })
            // Picker titles, paths, and dirty markers follow main-window metadata changes.
            // Keep these separate from text revisions and from high-frequency caret notifications.
            let metadata: [AnyPublisher<Void, Never>] = [
                document.$url.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                document.$savedText.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                document.$encoding.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                document.$lineEnding.dropFirst().map { _ in () }.eraseToAnyPublisher(),
                document.$hasBOM.dropFirst().map { _ in () }.eraseToAnyPublisher()
            ]
            documentObservations.append(Publishers.MergeMany(metadata).sink { [weak self] _ in
                self?.objectWillChange.send()
            })
        }
    }

    func refresh() { invalidate(cancelPendingFile: true) }

    private func sourceChanged() {
        preferredHunk = nil
        invalidate(cancelPendingFile: true, preserveSelection: false)
    }

    private func invalidate(cancelPendingFile: Bool, preserveSelection: Bool = true) {
        // Text publication and the explicit merge refresh may both invalidate before a new result.
        // Only a real selection should replace the preference retained from the previous result.
        if preserveSelection, let selectedHunk { preferredHunk = selectedHunk }
        generation &+= 1
        task?.cancel()
        work?.cancel()
        work = nil
        snapshotIDs = nil
        resultGeneration = nil
        result = nil
        selectedHunk = nil
        targetRow = nil
        if cancelPendingFile { pendingFile = nil }
        guard !stopped else { isComputing = false; resumeWaiters(); return }
        isComputing = true
        let revision = generation
        task = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 70_000_000) } catch { return }
            guard let self, self.generation == revision, !self.stopped else { return }
            self.startComparison(revision: revision)
        }
    }

    private func startComparison(revision: Int) {
        // Opening is asynchronous; the existing selectors must not re-enable old ranges in the meantime.
        guard pendingFile == nil else { return }
        guard let left = leftDocument, let right = rightDocument else {
            finishWithoutResult { L("请选择左右两侧的文件。") }; return
        }
        guard left.id != right.id else { finishWithoutResult { L("请选择两个不同的文件。") }; return }
        guard !left.isLargeFile, !right.isLargeFile else {
            finishWithoutResult { L("文件对比暂不支持只读大文件，请选择不超过 8 MiB 的普通文档。") }; return
        }
        let leftText = left.text, rightText = right.text
        guard !leftText.utf8.contains(0), !rightText.utf8.contains(0) else {
            finishWithoutResult { L("文件对比仅支持文本文件，不能比较包含空字符的内容。") }; return
        }
        let ids = (left.id, right.id)
        let worker = Task.detached(priority: .userInitiated) { try FileComparisonService.compare(left: leftText, right: rightText) }
        work = worker
        task = Task { @MainActor [weak self] in
            do {
                let comparison = try await worker.value
                guard let self, !self.stopped, self.generation == revision,
                      self.leftID == ids.0, self.rightID == ids.1,
                      self.leftDocument?.text.utf8.elementsEqual(leftText.utf8) == true,
                      self.rightDocument?.text.utf8.elementsEqual(rightText.utf8) == true else { return }
                self.snapshotIDs = ids
                self.resultGeneration = revision
                self.result = comparison
                self.isComputing = false
                let isCoarse = comparison.isCoarse, count = comparison.hunks.count
                self.statusMessage = {
                    isCoarse ? L("差异较复杂，已合并为较大的区块。") : count == 0 ? L("文件内容相同。") : LF("共 %d 个差异区块", count)
                }
                if !comparison.hunks.isEmpty {
                    self.selectHunk(min(self.preferredHunk ?? 0, comparison.hunks.count - 1), reveal: !self.suppressInputReveal)
                }
                self.suppressInputReveal = false
                self.work = nil
                self.resumeWaiters()
            } catch {
                guard let self, !self.stopped, self.generation == revision else { return }
                self.finishWithoutResult { Self.message(for: error) }
            }
        }
    }

    private func finishWithoutResult(_ message: @escaping () -> String) {
        isComputing = false
        statusMessage = message
        work = nil
        resumeWaiters()
    }

    private func resumeWaiters() {
        let pending = waiters
        waiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    /// Wait without polling while computation or asynchronous source opening settles.
    func waitForComparison() async {
        while !stopped && isComputing {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    func selectHunk(_ index: Int, reveal: Bool = true) {
        guard snapshotIsCurrent, let result, result.hunks.indices.contains(index) else { return }
        selectedHunk = index
        guard reveal else { return }
        targetRow = result.hunks[index].rows.lowerBound
        navigationID &+= 1
    }

    /// Navigate to any aligned row, including equal rows without a difference marker.
    func navigate(to row: Int) {
        guard snapshotIsCurrent, let result, !result.rows.isEmpty else { return }
        let clamped = min(result.rows.count - 1, max(0, row))
        selectedHunk = result.hunks.firstIndex(where: { $0.rows.contains(clamped) })
        targetRow = clamped
        navigationID &+= 1
    }
    func previousDifference() {
        guard let count = result?.hunks.count, count > 0 else { return }
        selectHunk(((selectedHunk ?? 0) - 1 + count) % count)
    }
    func nextDifference() {
        guard let count = result?.hunks.count, count > 0 else { return }
        selectHunk(((selectedHunk ?? -1) + 1) % count)
    }

    func applyHunk(_ index: Int, direction: FileComparisonDirection) {
        let side: FileComparisonSide = direction == .leftToRight ? .right : .left
        guard canMerge(into: side), let state, let result, let left = leftDocument, let right = rightDocument, let target = document(side) else { return }
        do {
            let edit = try FileComparisonService.edit(result: result, hunk: index, direction: direction, currentLeft: left.text, currentRight: right.text)
            let surface = state.surface(for: target)
            guard !surface.textView.hasMarkedText(), !state.sessionTransition, target.canEdit() else { return }
            selectHunk(index, reveal: false)
            // Keep each block separate from typing and from the next block, even within one run-loop event.
            surface.textView.breakUndoCoalescing()
            let undo = surface.textView.undoManager
            if undo?.groupsByEvent == true, undo?.groupingLevel == 1 { undo?.endUndoGrouping() }
            let groupsByEvent = undo?.groupsByEvent ?? true
            undo?.groupsByEvent = false
            undo?.beginUndoGrouping()
            let changed = surface.replace(edit.range, with: edit.replacement)
            undo?.endUndoGrouping()
            undo?.groupsByEvent = groupsByEvent
            surface.textView.breakUndoCoalescing()
            if changed { lastUndoDocumentID = target.id; refresh() }
        } catch { statusMessage = { Self.message(for: error) } }
    }

    func undo(_ side: FileComparisonSide) {
        guard let undo = undoManager(side), undo.canUndo else { return }
        lastUndoDocumentID = document(side)?.id
        undo.undo()
        refresh()
    }

    func format(_ side: FileComparisonSide) {
        guard canMutate(side), let state, let document = document(side), !document.isLargeFile else { return }
        do {
            let formatted = try StructuralFormatter.format(document.text, language: document.language, tabWidth: settings.tabWidth)
            guard !formatted.utf8.elementsEqual(document.text.utf8) else { return }
            let surface = state.surface(for: document)
            _ = surface.replace(NSRange(location: 0, length: (document.text as NSString).length), with: formatted)
            refresh()
        } catch { statusMessage = { L(error.localizedDescription) } }
    }

    func formatBoth() {
        format(.left)
        format(.right)
    }

    func save(_ side: FileComparisonSide) async {
        guard canMutate(side), let target = document(side), let state else { return }
        _ = await state.save(target)
        objectWillChange.send()
    }

    func chooseFile(_ side: FileComparisonSide) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { loadFile(url, side: side) }
    }

    func loadFile(_ url: URL, side: FileComparisonSide) {
        guard !stopped, let state else { return }
        invalidate(cancelPendingFile: true)
        pendingFile = (url.standardizedFileURL.resolvingSymlinksInPath(), side)
        state.openFromUser(url)
        resolvePendingFile()
    }

    private func resolvePendingFile() {
        guard let pendingFile, let state, !stopped,
              let document = state.documents.first(where: { $0.url?.standardizedFileURL.resolvingSymlinksInPath() == pendingFile.url }) else { return }
        self.pendingFile = nil
        if pendingFile.side == .left { leftID = document.id } else { rightID = document.id }
        refresh()
    }

    func swapSides() {
        let previous = leftID
        leftID = rightID
        rightID = previous
    }

    func stop() {
        leftDocument?.finishExternalComposition?()
        rightDocument?.finishExternalComposition?()
        stopped = true
        invalidate(cancelPendingFile: true)
        observations.removeAll()
        documentObservations.removeAll()
        task = nil
        statusMessage = { "" }
    }

    private static func message(for error: Error) -> String {
        guard let error = error as? FileComparisonError else { return error.localizedDescription }
        switch error {
        case .inputTooLarge: return L("文件对比每侧最多支持 8 MiB 文本。")
        case .tooManyLines: return L("文件对比每侧最多支持 200,000 行。")
        case .tooManyRows: return L("文件对比最多支持 400,000 个对齐行。")
        case .staleResult: return L("文件已更改，请等待重新比较后再应用区块。")
        case .invalidHunk: return L("所选差异区块已不存在。")
        }
    }
}
