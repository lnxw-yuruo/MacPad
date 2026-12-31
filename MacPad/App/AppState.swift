import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var documents: [EditorDocument] = [] { didSet { cancelSearch() } }
    @Published var selectedID: UUID? { didSet { if selectedID != oldValue { openSelectionGeneration += 1; cancelSearch() }; persistSelection() } }
    @Published var searchFeedback = ""
    let findPanel = FindPanelController()
    @Published var error: String?
    @Published private(set) var sessionIssue: String?
    @Published var message = ""
    @Published var showFind = false { didSet { if oldValue && !showFind { cancelSearch() } } }
    @Published var showGoto = false
    @Published var gotoLine = "1"
    @Published var search = SearchOptions() {
        didSet {
            if search != oldValue { cancelSearch() }
            if search.query != oldValue.query || search.caseSensitive != oldValue.caseSensitive
                || search.wholeWord != oldValue.wholeWord || search.regularExpression != oldValue.regularExpression {
                searchMatchView?.searchMatchRange = nil
                searchMatchView?.searchMatchRanges = []
            }
        }
    }
    @Published private(set) var searchIsBusy = false
    // Injectable result-delivery scheduler; production uses immediate delivery.
    var searchDelivery: @Sendable () async -> Void = {}
    @Published var recent: [URL] = []
    @Published var showColumnEdit = false
    @Published var showPrivacy = false
    @Published var showComparison = false
    let fileAccess: FileAccessService
    private let requiresFileAuthorization: Bool
    private var pendingSelections: [URL: NSRange] = [:]
    private weak var searchMatchView: EditorTextView?
    let settings = EditorSettings()
    let workspace = WorkspaceService()
    private var workspaceObservation: AnyCancellable?
    private var journal: SessionJournal? { didSet { oldValue?.onDurabilityError = nil; observeJournalFailures() } }
    private let sessionDirectory: URL
    private let emergencySession: SessionEmergencyStore
    private var importedEmergency: [SessionEmergencyStore.Recovery] = []
    private var importedBackupIDs = Set<String>()
    private let createJournal: (URL) throws -> SessionJournal
    private var sessionWriteSuspended = false
    private var startupRecoveryPending = false
    private var startupRecoveryMerged = false
    private var sessionGeneration = 0
    private let sessionQueue = DispatchQueue(label: "local.macpad.session", qos: .utility)
    private var timer: Timer?
    private var searchTask: Task<Void, Never>?
    @Published private(set) var savingDocumentIDs = Set<UUID>()
    @Published private(set) var sessionTransition = false
    private var saveJobs: [UUID: Task<Bool, Never>] = [:]
    private var sessionJob: Task<Bool, Never>?
    private var sessionJobID: UUID?
    private var sessionCloseHolds = 0
    private var savingTargets: [UUID: URL] = [:]
    var savePreparationHook: @Sendable () -> Void = {}
    var saveCommitHook: @Sendable () -> Void = {}
    var recoveryIOHook: @Sendable () -> Void = {}
    var confirmSaveOverwrite: ((URL) -> Bool)?
    private var opening = Set<URL>()
    private var openJobs: [URL: Task<Void, Never>] = [:]
    private var openRequests: [URL: UUID] = [:]
    private var openPreviousIDs: [URL: UUID] = [:]
    private var openResolvedURLs: [URL: URL] = [:]
    private var latestOpenRequest: UUID?
    private var openSelectionGeneration = 0
    var openDelivery: @Sendable (URL) async -> Void = { _ in }
    private var findGeneration = 0
    private var lastZeroMatch: (id: UUID, options: SearchOptions, range: NSRange, replaced: Bool)?
    private var lastCheckpoint = Date.distantPast
    private var externalCheckGeneration: UInt64 = 0
    static let languages = ["Plain Text", "Java", "JavaScript", "TypeScript", "Python", "SQL", "JSON", "XML", "HTML", "CSS", "YAML", "Markdown", "Shell", "Properties", "Go", "Swift"]

    init(sessionDirectory: URL? = nil, fileAccess: FileAccessService? = nil, createJournal: @escaping (URL) throws -> SessionJournal = { try SessionJournal.recover(directory: $0, durability: .background) }) {
        let base = sessionDirectory ?? MacPadEnvironment.testRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacPad")
        self.sessionDirectory = base
        self.fileAccess = fileAccess ?? FileAccessService(directory: base)
#if MACPAD_APP_STORE
        requiresFileAuthorization = true
#else
        requiresFileAuthorization = fileAccess != nil
#endif
        if requiresFileAuthorization { workspace.fileAccess = self.fileAccess }
        self.createJournal = createJournal
        self.emergencySession = SessionEmergencyStore(directory: base)
        workspace.describeError = { [weak self] in self?.fileAuthorizationMessage($0) ?? $0.localizedDescription }
        do { journal = try createJournal(base) }
        catch { reportSessionFailure(error) }
        observeJournalFailures()
        importedBackupIDs = Set(journal?.snapshot.importedBackupIDs ?? [])
        recent = (MacPadEnvironment.defaults.stringArray(forKey: "recent") ?? []).map { URL(fileURLWithPath: $0) }
        var emergencySnapshot: SessionSnapshot?
        do {
            if journal != nil {
                importedEmergency = try emergencySession.recoverable()
                emergencySnapshot = recoveredEmergencySnapshot(importedEmergency, baseline: journal?.snapshot)
            }
        }
        catch { reportSessionFailure(error) }
        startupRecoveryPending = (journal == nil && emergencySnapshot == nil) || emergencySnapshot?.needsStartupRecoveryMerge == true
        var didRestoreSession = false
        // An emergency backup carries unsaved changes from a failed normal write.
        if settings.restoreSession || emergencySnapshot != nil {
            if let snapshot = emergencySnapshot ?? journal?.snapshot {
                importedBackupIDs = Set(snapshot.importedBackupIDs ?? [])
                didRestoreSession = emergencySnapshot != nil || journal?.hasRecoveredSession == true
                let urls = snapshot.documents.compactMap(\.url) + (snapshot.workspace.map { [$0.rootURL] } ?? [])
                let access = requiresFileAuthorization ? self.fileAccess.acquireBatch(urls) : [:]
                documents = snapshot.documents.map { restoredDocument(from: $0, access: $0.url.flatMap { access[$0] }) }
                if var savedWorkspace = snapshot.workspace {
                    if case .success(let lease) = access[savedWorkspace.rootURL] {
                        let previous = savedWorkspace.rootURL
                        savedWorkspace.rootURL = lease.url
                        savedWorkspace.expandedPaths = savedWorkspace.expandedPaths.map {
                            FileManagementService.remap(URL(fileURLWithPath: $0), from: previous, to: lease.url).path
                        }
                    }
                    workspace.restore(savedWorkspace)
                }
                selectedID = snapshot.selectedID
            }
        }
        workspace.onChange = { [weak self] in self?.persistWorkspace() }
        workspaceObservation = workspace.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        for document in documents { attach(document) }
        if let warning = journal?.recoveryWarning { message = warning }
        if documents.isEmpty && !didRestoreSession { newDocument() }
        if active == nil { selectedID = documents.first?.id }
        if !importedEmergency.isEmpty, journal != nil { _ = retrySessionSaving() }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, Date().timeIntervalSince(self.lastCheckpoint) >= self.settings.snapshotInterval else { return }
                self.lastCheckpoint = Date()
                self.checkpoint()
                self.checkExternalChanges()
            }
        }
    }

    deinit {
        timer?.invalidate()
        searchTask?.cancel()
        sessionJob?.cancel()
        for task in openJobs.values { task.cancel() }
        for task in saveJobs.values { task.cancel() }
        journal?.onDurabilityError = nil
    }

    var active: EditorDocument? { documents.first { $0.id == selectedID } }
    func presentComparison() {
        showComparison = true
    }
    var canEditActive: Bool { active?.isLargeFile == false && !sessionTransition }
    @discardableResult func requireEditingPermission() -> Bool {
        guard !sessionTransition else { message = L("正在保存会话，请稍候再执行此操作。"); return false }
        return true
    }
    private func refreshEditingPermissions() {
        for document in documents { document.surface?.textView.isEditable = !sessionTransition }
    }
    func surface(for document: EditorDocument) -> EditorSurface {
        if let surface = document.surface { return surface }
        let surface = EditorSurface(document: document, settings: settings)
        surface.textView.isEditable = !sessionTransition
        var previousTabularNotice = ""
        surface.onTabularNotice = { [weak self] notice in
            guard let self else { return }
            if !notice.isEmpty { self.message = notice }
            else if !previousTabularNotice.isEmpty && self.message == previousTabularNotice { self.message = "" }
            previousTabularNotice = notice
        }
        document.surface = surface
        return surface
    }
    func newDocument() {
        guard !sessionTransition else { return }
        let occupiedNames = Set(documents.lazy.filter { $0.url == nil }.map(\.untitledName))
        var number = 1
        while occupiedNames.contains("new \(number)") { number += 1 }
        let document = EditorDocument(encoding: TextEncoding(rawValue: settings.defaultEncoding) ?? .utf8, lineEnding: LineEnding(rawValue: settings.defaultEnding) ?? .lf, name: "new \(number)")
        attach(document)
        documents.append(document)
        persistMembership()
        selectedID = document.id
    }
    func reorderTab(from: Int, to: Int) {
        documents.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        persistMembership()
    }
    func selectRelative(_ step: Int) {
        guard !sessionTransition, !documents.isEmpty else { return }
        let index = documents.firstIndex { $0.id == selectedID } ?? 0
        selectedID = documents[(index + step + documents.count) % documents.count].id
    }
    func openFolderPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { openFolder(url) }
    }
    func openFolder(_ url: URL) {
        guard rememberUserSelection(url) else { return }
        workspace.open(url)
    }
    func toggleSidebar() { workspace.sidebarVisible.toggle() }
    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK { panel.urls.forEach { openFromUser($0) } }
    }
    func openFromUser(_ url: URL, encoding: TextEncoding? = nil) {
        startOpen(url, encoding: encoding, rememberSelection: true)
    }
    @discardableResult func rememberUserSelection(_ url: URL) -> Bool {
        do {
            try fileAccess.remember(url)
            return true
        } catch {
            if requiresFileAuthorization { self.error = fileAuthorizationMessage(error); return false }
            return true
        }
    }
    private func acquireFileAccess(_ url: URL) throws -> FileAccessLease? {
        if requiresFileAuthorization { return try fileAccess.acquire(url) }
        return try? fileAccess.acquire(url)
    }
    private func fileAuthorizationMessage(_ failure: Error) -> String {
        if let issue = failure as? FileAccessService.Failure {
            switch issue {
            case .permission(let url): return LF("无法访问 %@。请重新选择文件或所在文件夹，已有草稿会继续保留。", url.path)
            case .invalidStore: return L("文件访问授权记录无法读取，原记录已保留。请重新选择文件或所在文件夹以恢复授权。")
            }
        }
        return L("文件访问授权不可用，请重新选择文件或所在文件夹。已有草稿会继续保留。") + "\n" + failure.localizedDescription
    }
    func open(_ input: URL, encoding: TextEncoding? = nil) {
        startOpen(input, encoding: encoding, rememberSelection: false)
    }
    /// Cancels delivery as well as the detached reader. Used before termination.
    func cancelPendingOpens() {
        for task in openJobs.values { task.cancel() }
        openJobs.removeAll()
        openRequests.removeAll()
        openPreviousIDs.removeAll()
        openResolvedURLs.removeAll()
        opening.removeAll()
        pendingSelections.removeAll()
        latestOpenRequest = nil
    }
    func cancelPendingOpens(for document: EditorDocument) {
        let keys = openRequests.keys.filter {
            openPreviousIDs[$0] == document.id || $0 == document.url || openResolvedURLs[$0] == document.url
        }
        for key in keys { cancelOpen(key) }
    }
    private func cancelOpen(_ key: URL) {
        openJobs.removeValue(forKey: key)?.cancel()
        openRequests.removeValue(forKey: key)
        openPreviousIDs.removeValue(forKey: key)
        if let resolved = openResolvedURLs.removeValue(forKey: key) {
            pendingSelections.removeValue(forKey: resolved)
            if !openResolvedURLs.values.contains(resolved) { opening.remove(resolved) }
        }
        opening.remove(key)
        pendingSelections.removeValue(forKey: key)
        opening = Set(openRequests.keys).union(openResolvedURLs.values)
    }
    private func startOpen(_ input: URL, encoding: TextEncoding?, rememberSelection: Bool) {
        guard !sessionTransition else { return }
        let key = input.standardizedFileURL
        let requestedRange = pendingSelections[key]
        if openRequests[key] != nil { cancelOpen(key) }
        if let requestedRange { pendingSelections[key] = requestedRange }
        let request = UUID()
        latestOpenRequest = request
        let focusGeneration = openSelectionGeneration
        let source = documents.first { $0.url == key }
        if let source, encoding == nil, !rememberSelection {
            selectedID = source.id
            return
        }
        if let source, encoding != nil {
            guard confirmDiscard(source, afterSave: { [weak self] in self?.startOpen(input, encoding: encoding, rememberSelection: rememberSelection) }) else { return }
        }
        let sourceSnapshot = source.map { ($0.text, $0.encoding, $0.lineEnding, $0.hasBOM, $0.url) }
        openRequests[key] = request
        openPreviousIDs[key] = source?.id
        opening.insert(key)
        let access = fileAccess
        let needsAuthorization = requiresFileAuthorization
        openJobs[key] = Task { [self] in
            defer {
                if openRequests[key] == request {
                    openJobs.removeValue(forKey: key)
                    openRequests.removeValue(forKey: key)
                    openPreviousIDs.removeValue(forKey: key)
                    if let resolved = openResolvedURLs.removeValue(forKey: key), !openResolvedURLs.values.contains(resolved) { opening.remove(resolved) }
                    opening.remove(key)
                    opening = Set(openRequests.keys).union(openResolvedURLs.values)
                }
            }
            do {
                let prepared = try await BackgroundWork.perform { () -> (URL, FileAccessLease?) in
                    try Task.checkCancellation()
                    if rememberSelection {
                        do { try access.remember(input) }
                        catch { if needsAuthorization { throw error } }
                    }
                    try Task.checkCancellation()
                    let lease: FileAccessLease?
                    if needsAuthorization { lease = try access.acquire(input) }
                    else { lease = try? access.acquire(input) }
                    try Task.checkCancellation()
                    let url = (lease?.url ?? input).standardizedFileURL.resolvingSymlinksInPath()
                    return (url, lease)
                }
                guard !Task.isCancelled, openRequests[key] == request else { return }
                let (url, lease) = prepared
                openResolvedURLs[key] = url
                opening.insert(url)
                let previous = documents.first { $0.url == url || $0.url == key }
                if let source {
                    guard documents.contains(where: { $0 === source }) else { return }
                    if encoding != nil, let snapshot = sourceSnapshot {
                        guard previous === source, source.text.utf8.elementsEqual(snapshot.0.utf8), source.encoding == snapshot.1,
                              source.lineEnding == snapshot.2, source.hasBOM == snapshot.3, source.url == snapshot.4 else {
                            error = L("读取期间文档发生编辑，已保留编辑内容，请再次执行重新打开。")
                            return
                        }
                    }
                }
                if encoding == nil, let previous {
                    previous.fileAccessLease = lease ?? previous.fileAccessLease
                    if latestOpenRequest == request, openSelectionGeneration == focusGeneration { selectedID = previous.id }
                    return
                }
                if let previous {
                    openPreviousIDs[key] = previous.id
                    guard (source != nil || confirmDiscard(previous, afterSave: { [weak self] in self?.startOpen(input, encoding: encoding, rememberSelection: rememberSelection) })),
                          !Task.isCancelled, openRequests[key] == request else { return }
                }
                let previousText = previous?.text
                let previousEncoding = previous?.encoding
                let previousEnding = previous?.lineEnding
                let previousBOM = previous?.hasBOM
                let contents = try await BackgroundWork.perform { try FileOpenService.load(url, encoding: encoding) }
                await openDelivery(url)
                guard !Task.isCancelled, openRequests[key] == request else { return }
                if let previous {
                    guard documents.contains(where: { $0 === previous }), previous.url == url || previous.url == key,
                          previous.text.utf8.elementsEqual((previousText ?? "").utf8), previous.encoding == previousEncoding,
                          previous.lineEnding == previousEnding, previous.hasBOM == previousBOM else {
                        error = L("读取期间文档发生编辑，已保留编辑内容，请再次执行重新打开。")
                        return
                    }
                } else if documents.contains(where: { $0.url == url }) { return }
                let document: EditorDocument
                switch contents {
                case .large:
                    guard encoding == nil || encoding == .utf8 || encoding == .utf8BOM else {
                        error = L("大文件查看器仅支持 UTF-8，请选择 UTF-8 编码重新打开。")
                        return
                    }
                    document = EditorDocument(url: url, savedText: "")
                    document.isLargeFile = true
                case .text(let loaded, let originalData):
                    let normalized = LineEnding.lf.normalize(loaded.text)
                    document = EditorDocument(text: normalized, url: url, savedText: normalized,
                        encoding: loaded.encoding, lineEnding: loaded.lineEnding, hasBOM: loaded.hasBOM)
                    document.diskData = originalData
                    if loaded.isEncodingGuess { message = L("编码为推测结果，可通过编码菜单指定编码重新打开。") }
                }
                if let previous {
                    previous.surface?.textView.delegate = nil
                    previous.surface = nil
                    previous.onChange = nil
                    documents.removeAll { $0 === previous }
                }
                document.fileAccessLease = lease
                attach(document)
                documents.append(document)
                persistMembership()
                if latestOpenRequest == request, openSelectionGeneration == focusGeneration { selectedID = document.id }
                if let range = pendingSelections.removeValue(forKey: url) ?? pendingSelections.removeValue(forKey: key), !document.isLargeFile {
                    revealSearchMatch(range, in: document)
                }
                addRecent(url)
                checkpoint()
            } catch is CancellationError { }
            catch {
                guard !Task.isCancelled, openRequests[key] == request else { return }
                if error is FileAccessService.Failure { self.error = fileAuthorizationMessage(error) }
                else { self.error = LF("无法打开 %@\n%@\n可尝试编码菜单中的指定编码打开。", input.lastPathComponent, error.localizedDescription) }
            }
        }
    }
    func openWithEncoding(_ encoding: TextEncoding) {
        let panel = NSOpenPanel()
        if panel.runModal() == .OK, let url = panel.url { openFromUser(url, encoding: encoding) }
    }
    func openResult(_ url: URL, range: NSRange) {
        let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
        if let document = documents.first(where: { $0.url == normalized }) {
            selectedID = document.id
            revealSearchMatch(range, in: document)
        } else {
            pendingSelections[normalized] = range
            open(normalized)
        }
    }
    private func addRecent(_ url: URL) {
        recent.removeAll { $0 == url }
        recent.insert(url, at: 0)
        recent = Array(recent.prefix(settings.recentLimit))
        MacPadEnvironment.defaults.set(recent.map(\.path), forKey: "recent")
        if MacPadEnvironment.testRoot == nil { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
    }

    @discardableResult func save(_ document: EditorDocument, saveAs: Bool = false) async -> Bool {
        if let job = saveJobs[document.id] { return await job.value }
        guard !sessionTransition, documents.contains(where: { $0 === document }) else { return false }
        savingDocumentIDs.insert(document.id)
        let job = Task { [weak self, weak document] in
            guard let self, let document else { return false }
            return await self.performSave(document, saveAs: saveAs)
        }
        saveJobs[document.id] = job
        let result = await job.value
        saveJobs[document.id] = nil
        savingTargets[document.id] = nil
        savingDocumentIDs.remove(document.id)
        return result
    }
    private func performSave(_ document: EditorDocument, saveAs: Bool) async -> Bool {
        guard !document.isLargeFile else { message = L("大文件模式为只读。"); return false }
        guard finishPendingComposition(document) else { return false }
        var target = document.url
        var panelAccess: FileAccessLease?
        if target == nil || saveAs {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = document.title
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            target = url.standardizedFileURL.resolvingSymlinksInPath()
            let started = url.startAccessingSecurityScopedResource()
            panelAccess = FileAccessLease(url: url) { if started { url.stopAccessingSecurityScopedResource() } }
        }
        guard var target else { return false }
        let lease: FileAccessLease?
        do {
            if let panelAccess { lease = panelAccess }
            else {
                let service = fileAccess, required = requiresFileAuthorization, selectedTarget = target
                lease = try await BackgroundWork.perform {
                    if required { return try service.acquire(selectedTarget) }
                    return try? service.acquire(selectedTarget)
                }
            }
            if let resolved = lease?.url { target = resolved }
        } catch { self.error = fileAuthorizationMessage(error); return false }
        if documents.contains(where: { $0.id != document.id && $0.url == target }) || savingTargets.contains(where: { $0.key != document.id && $0.value == target }) {
            error = L("该路径已在另一标签中打开，请选择其他路径。")
            return false
        }
        savingTargets[document.id] = target
        // A refreshed bookmark changes the source identity even if overwrite is cancelled.
        if !saveAs, document.url != nil, document.url != target {
            document.url = target
            document.fileAccessLease = lease
            if !sessionWriteSuspended {
                do { try journal?.upsert(document.snapshot()) } catch { reportSessionFailure(error) }
            }
        }
        let originalURL = document.url
        let request = FileSaveRequest(url: target, text: document.text, encoding: document.encoding,
                                      lineEnding: document.lineEnding, hasBOM: document.hasBOM,
                                      baseline: document.diskData, checkConflict: !saveAs && originalURL != nil)
        let prepareHook = savePreparationHook, commitHook = saveCommitHook
        do {
            let plan = try await BackgroundWork.perform { try FileSaveService.prepare(request, beforeIO: prepareHook) }
            guard !Task.isCancelled, documents.contains(where: { $0 === document }), document.url == originalURL,
                  document.text.utf8.elementsEqual(request.text.utf8), document.encoding == request.encoding,
                  document.lineEnding == request.lineEnding, document.hasBOM == request.hasBOM else {
                message = L("文档在保存准备期间发生变化，请重新保存。")
                return false
            }
            var confirmed = false
            if plan.requiresConfirmation {
                if let confirmSaveOverwrite {
                    guard confirmSaveOverwrite(target) else { return false }
                    confirmed = true
                } else {
                    let alert = NSAlert()
                    alert.messageText = L("文件已被其他程序修改")
                    alert.informativeText = LF("覆盖 %@ 将使用当前编辑内容。", target.path)
                    alert.addButton(withTitle: L("取消")); alert.addButton(withTitle: L("覆盖"))
                    guard alert.runModal() == .alertSecondButtonReturn else { return false }
                    confirmed = true
                }
            }
            guard !Task.isCancelled, documents.contains(where: { $0 === document }), document.url == originalURL,
                  document.text.utf8.elementsEqual(request.text.utf8), document.encoding == request.encoding,
                  document.lineEnding == request.lineEnding, document.hasBOM == request.hasBOM else { return false }
            let consent = confirmed
            try await BackgroundWork.perform { try FileSaveService.commit(plan, confirmed: consent, beforeIO: commitHook) }
            // Once atomic commit succeeds, reflect its exact snapshot even if newer edits arrived during I/O.
            document.url = target
            document.fileAccessLease = lease
            if panelAccess != nil {
                let service = fileAccess
                let durableTarget = target
                do {
                    let durableLease = try await BackgroundWork.perform { () -> FileAccessLease? in
                        try service.remember(durableTarget)
                        return try service.acquire(durableTarget)
                    }
                    document.fileAccessLease = durableLease ?? panelAccess
                } catch {
                    if requiresFileAuthorization { message = L("文件已保存，但访问授权未能持久化。下次打开时可能需要重新选择文件。") }
                }
            }
            document.savedText = request.text
            document.savedEncoding = request.encoding
            document.savedLineEnding = request.lineEnding
            document.savedBOM = request.hasBOM
            document.diskData = plan.data
            if active === document, message == L("文件已在外部修改。保存前会确认覆盖，也可通过编码菜单重新打开。") { message = "" }
            addRecent(target)
            if !sessionWriteSuspended {
                do { try journal?.upsert(document.snapshot()) } catch { reportSessionFailure(error) }
            }
            checkpoint()
            return true
        } catch is CancellationError { message = L("保存已取消，编辑内容保留。"); return false }
        catch { self.error = LF("保存失败，编辑内容保留。\n%@", L(error.localizedDescription)); return false }
    }
    func cancelSaves() { for job in saveJobs.values { job.cancel() } }
    func waitForSaves() async { for job in Array(saveJobs.values) { _ = await job.value } }
    func saveActive(asNew: Bool = false) { if let active { Task { _ = await save(active, saveAs: asNew) } } }
    func saveAll() { Task { for document in documents where document.isDirty || document.url == nil { _ = await save(document) } } }
    func confirmDiscard(_ document: EditorDocument, afterSave: (() -> Void)? = nil) -> Bool {
        guard !savingDocumentIDs.contains(document.id), !sessionTransition else { message = L("正在保存，请稍候再执行此操作。"); return false }
        guard finishPendingComposition(document) else { return false }
        guard document.isDirty else { return true }
        let alert = NSAlert()
        alert.messageText = LF("保存对“%@”的修改？", document.title)
        alert.informativeText = L("选择不保存会放弃当前编辑内容。")
        alert.addButton(withTitle: L("保存"))
        alert.addButton(withTitle: L("取消"))
        alert.addButton(withTitle: L("不保存"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { if await save(document) { afterSave?() } }
            return false
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }
    func close(_ document: EditorDocument) {
        guard !sessionTransition else { return }
        guard let index = documents.firstIndex(where: { $0 === document }), confirmDiscard(document, afterSave: { [weak self, weak document] in if let self, let document { self.close(document) } }) else { return }
        cancelPendingOpens(for: document)
        document.onChange = nil
        document.surface?.textView.delegate = nil
        document.surface = nil
        documents.removeAll { $0.id == document.id }
        if selectedID == document.id { selectedID = documents.isEmpty ? nil : documents[min(index, documents.count - 1)].id }
        persistMembership()
        checkpoint()
    }
    func closeOthers(_ document: EditorDocument, rightOnly: Bool = false) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        let targets = rightOnly ? Array(documents.dropFirst(index + 1)) : documents.filter { $0.id != document.id }
        for item in targets { close(item) }
    }
    private func observeJournalFailures() {
        guard let writer = journal else { return }
        writer.onDurabilityError = { [weak self, weak writer] failure in
            Task { @MainActor in
                guard let self, let writer, self.journal === writer, writer.durabilityError != nil else { return }
                self.reportSessionFailure(failure)
            }
        }
    }
    private func persistenceIO<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                do { continuation.resume(returning: try operation()) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    private func updateSessionTransition() {
        let next = sessionJob != nil || sessionCloseHolds > 0
        if sessionTransition != next { sessionTransition = next }
        refreshEditingPermissions()
    }
    func beginSessionClose() {
        for document in documents { document.finishExternalComposition?() }
        sessionCloseHolds += 1
        updateSessionTransition()
        cancelPendingOpens()
        cancelSearch()
    }
    func endSessionClose() {
        sessionCloseHolds = max(0, sessionCloseHolds - 1)
        updateSessionTransition()
    }
    private func withSessionTransition(_ operation: @escaping @MainActor () async -> Bool) async -> Bool {
        while let pending = sessionJob { _ = await pending.value }
        for document in documents { document.finishExternalComposition?() }
        let id = UUID()
        let task = Task { [self] in
            let result = await operation()
            if sessionJobID == id {
                sessionJob = nil
                sessionJobID = nil
                updateSessionTransition()
            }
            return result
        }
        sessionJobID = id
        sessionJob = task
        updateSessionTransition()
        return await task.value
    }
    @discardableResult func retrySessionSavingAsync() async -> Bool {
        await withSessionTransition { [self] in await performSessionRetry() }
    }
    private func performSessionRetry() async -> Bool {
        cancelPendingOpens()
        let pendingSearch = searchTask
        cancelSearch()
        await waitForSaves()
        await pendingSearch?.value
        sessionGeneration += 1
        let wasSuspended = sessionWriteSuspended
        sessionWriteSuspended = true
        let existing = journal
        let make = createJournal
        let directory = sessionDirectory
        let emergency = emergencySession
        do {
            let writer = try await persistenceIO { () -> SessionJournal in
                if let existing {
                    do { try existing.retryDurability(); return existing }
                    catch { existing.closeForRecovery() }
                }
                return try make(directory)
            }
            journal = writer
            if startupRecoveryPending && !startupRecoveryMerged {
                mergeStartupRecovery(writer.snapshot)
                startupRecoveryMerged = true
            }
            let recovered = try await persistenceIO { try emergency.recoverable() }
            let knownURLs = Set(importedEmergency.map(\.url))
            let additions = recovered.filter { !knownURLs.contains($0.url) }
            if let merged = recoveredEmergencySnapshot(additions, baseline: currentSnapshot()) { mergeEmergencyIntoLive(merged) }
            importedEmergency.append(contentsOf: additions)
            let snapshot = currentSnapshot()
            let sources = importedEmergency
            try await persistenceIO {
                try writer.replaceSession(snapshot)
                try writer.checkpoint()
                try writer.flush()
                try emergency.clear(sources)
            }
            importedEmergency.removeAll()
            startupRecoveryPending = false
            startupRecoveryMerged = false
            sessionWriteSuspended = false
            sessionIssue = nil
            // Selection/scroll may change while durability work runs; append the final positions without disk waiting.
            for document in documents { try writer.position(document.snapshot()) }
            try writer.select(selectedID)
            try await persistenceIO { try writer.flush() }
            return true
        } catch {
            sessionWriteSuspended = wasSuspended
            reportSessionFailure(error)
            return false
        }
    }
    func prepareTerminationAsync() async -> Bool {
        return await withSessionTransition { [self] in
            if await performSessionRetry() { return true }
            var snapshot = currentSnapshot()
            if startupRecoveryPending && !startupRecoveryMerged { snapshot.needsStartupRecoveryMerge = true }
            let captured = snapshot
            let emergency = emergencySession
            let beforeIO = recoveryIOHook
            do { try await persistenceIO { beforeIO(); try emergency.save(captured) }; return true }
            catch { reportSessionFailure(error); return false }
        }
    }
    func exportSessionAsync(to url: URL) async -> Bool {
        return await withSessionTransition { [self] in
            await waitForSaves()
            let snapshot = currentSnapshot()
            let beforeIO = recoveryIOHook
            do { try await persistenceIO { beforeIO(); try SessionService(url: url).save(snapshot) }; return true }
            catch { reportSessionFailure(error); return false }
        }
    }
    func exportSessionForExitAsync() async -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MacPad-session.json"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return await exportSessionAsync(to: url)
    }
    @discardableResult func clearArchivedRecoveryAsync() async throws -> Int {
        guard await retrySessionSavingAsync() else { throw CocoaError(.fileWriteUnknown) }
        let directory = sessionDirectory
        return try await persistenceIO {
            let candidates = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            var removed = 0
            for url in candidates where url.lastPathComponent.hasPrefix("session-damaged-") && url.pathExtension == "journal" {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                try FileManager.default.removeItem(at: url); removed += 1
            }
            return removed
        }
    }
    func prepareTermination() -> Bool {
        for document in documents { document.finishExternalComposition?() }
        if retrySessionSaving() { return true }
        do {
            var emergencySnapshot = currentSnapshot()
            if startupRecoveryPending && !startupRecoveryMerged { emergencySnapshot.needsStartupRecoveryMerge = true }
            try emergencySession.save(emergencySnapshot)
            return true
        } catch {
            reportSessionFailure(error)
            return false
        }
    }
    @discardableResult func retrySessionSaving() -> Bool {
        sessionGeneration += 1
        do {
            // Drain earlier checkpoints before releasing the single-writer lock.
            sessionQueue.sync { }
            if sessionWriteSuspended || journal == nil {
                if let existing = journal {
                    do { try existing.retryDurability() }
                    catch { existing.closeForRecovery(); journal = nil }
                }
                if journal == nil { journal = try createJournal(sessionDirectory) }
            }
            guard let writer = journal else { throw CocoaError(.fileWriteUnknown) }
            if startupRecoveryPending && !startupRecoveryMerged {
                mergeStartupRecovery(writer.snapshot)
                startupRecoveryMerged = true
            }
            let knownURLs = Set(importedEmergency.map(\.url))
            let additions = try emergencySession.recoverable().filter { !knownURLs.contains($0.url) }
            if let recovered = recoveredEmergencySnapshot(additions, baseline: currentSnapshot()) {
                mergeEmergencyIntoLive(recovered)
            }
            importedEmergency.append(contentsOf: additions)
            try writer.replaceSession(currentSnapshot())
            try writer.checkpoint()
            try emergencySession.clear(importedEmergency)
            importedEmergency.removeAll()
            startupRecoveryPending = false
            startupRecoveryMerged = false
            sessionWriteSuspended = false
            sessionIssue = nil
            return true
        } catch {
            reportSessionFailure(error)
            return false
        }
    }
    func exportSessionForExit() -> Bool {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MacPad-recovery.json"
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try exportSession(to: url)
            return true
        } catch {
            reportSessionFailure(error)
            return false
        }
    }
    func exportSession(to url: URL) throws {
        try SessionService(url: url).save(currentSnapshot())
    }
    var recoveryDirectory: URL { sessionDirectory }

    func chooseSessionBackup(importPreferences: Bool) async throws -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = L("选择旧版 MacPad 的会话数据文件夹。当前草稿和原始备份会继续保留。")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        var preferencesURL: URL?
        if importPreferences {
            let preferences = NSOpenPanel()
            preferences.allowedContentTypes = [.propertyList]
            preferences.message = L("可选取旧版偏好 plist 文件。取消可跳过偏好导入。")
            if preferences.runModal() == .OK { preferencesURL = preferences.url }
        }
        let count = try await importSessionBackup(from: url, preferencesURL: preferencesURL, importPreferences: importPreferences)
        return LF("已导入 %ld 个草稿。原始备份已保留。", count)
    }

    @discardableResult func importSessionBackup(from source: URL, preferencesURL: URL? = nil, importPreferences: Bool = false) async throws -> Int {
        guard await retrySessionSavingAsync() else { throw CocoaError(.fileWriteUnknown) }
        let destination = sessionDirectory
        let result = try await Task.detached(priority: .userInitiated) {
            try SessionContainerMigration.importBackup(from: source, into: destination, preferencesURL: preferencesURL)
        }.value
        let marker = result.archiveURL.lastPathComponent
        let previousCount = documents.count
        if !importedBackupIDs.contains(marker) {
            if let grants = result.grantsURL {
                do { try fileAccess.importGrants(from: grants) }
                catch { message = fileAuthorizationMessage(error) }
            }
            if let snapshot = result.snapshot { mergeEmergencyIntoLive(snapshot) }
            for snapshot in result.emergencySnapshots { mergeEmergencyIntoLive(snapshot) }
            importedBackupIDs.insert(marker)
            guard await retrySessionSavingAsync() else { throw CocoaError(.fileWriteUnknown) }
        }
        var importedPreferences = MacPadEnvironment.defaults.stringArray(forKey: "importedPreferenceBackups") ?? []
        if importPreferences, !importedPreferences.contains(marker) {
            for (key, value) in result.preferences { MacPadEnvironment.defaults.set(value, forKey: key) }
            settings.reload()
            recent = (MacPadEnvironment.defaults.stringArray(forKey: "recent") ?? []).map { URL(fileURLWithPath: $0) }
            importedPreferences.append(marker)
            MacPadEnvironment.defaults.set(importedPreferences, forKey: "importedPreferenceBackups")
        }
        if let warning = result.warning { message = L(warning) }
        return documents.count - previousCount
    }

    @discardableResult func clearArchivedRecovery() throws -> Int {
        guard retrySessionSaving() else { throw CocoaError(.fileWriteUnknown) }
        let candidates = try FileManager.default.contentsOfDirectory(at: sessionDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        var removed = 0
        for url in candidates where url.lastPathComponent.hasPrefix("session-damaged-") && url.pathExtension == "journal" {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            try FileManager.default.removeItem(at: url)
            removed += 1
        }
        return removed
    }
    private func reportSessionFailure(_ failure: Error) {
        sessionWriteSuspended = true
        let description = failure.localizedDescription
        if sessionIssue != description { sessionIssue = description }
    }
    private func restoredDocument(from item: DocumentSnapshot, access: Result<FileAccessLease, Error>? = nil) -> EditorDocument {
        let document = EditorDocument(id: item.id, text: item.text, url: item.url, savedText: item.savedText,
            encoding: item.encoding, lineEnding: item.lineEnding, hasBOM: item.hasBOM,
            selection: NSRange(location: item.selectionLocation, length: item.selectionLength), name: item.name ?? "new 1")
        document.scrollY = item.scrollOffset
        document.scrollX = item.scrollOffsetX ?? 0
        document.tableAlignment = item.tableAlignment ?? false
        if let url = item.url {
            do {
                document.fileAccessLease = try access.map { try $0.get() } ?? acquireFileAccess(url)
                if let resolved = document.fileAccessLease?.url { document.url = resolved }
            } catch { message = fileAuthorizationMessage(error) }
        }
        document.isLargeFile = item.isLargeFile ?? false
        document.largeLine = item.largeLine ?? 1
        if let language = item.language { document.language = language }
        document.savedEncoding = item.savedEncoding ?? item.encoding
        document.savedLineEnding = item.savedLineEnding ?? item.lineEnding
        document.savedBOM = item.savedBOM ?? item.hasBOM
        // A restored disk baseline is read only for conflict checks, never for overwriting the draft.
        if item.url != nil, let saved = item.savedText { document.diskData = try? EncodingService.encode(document.savedLineEnding.normalize(saved), encoding: document.savedEncoding, hasBOM: document.savedBOM) }
        return document
    }
    private func recoveredEmergencySnapshot(_ sources: [SessionEmergencyStore.Recovery], baseline: SessionSnapshot?) -> SessionSnapshot? {
        let previousImports = Set(baseline?.importedBackupIDs ?? [])
        let unapplied = sources.filter { !previousImports.contains($0.identifier) }
        guard !unapplied.isEmpty else { return nil }
        let complete = unapplied.last { $0.snapshot.needsStartupRecoveryMerge != true }
        var result = complete?.snapshot ?? baseline ?? SessionSnapshot(documents: [], selectedID: nil)
        var importedIDs = complete == nil ? Set<UUID>() : Set(result.documents.map(\.id))
        var importedBackups = previousImports.union(result.importedBackupIDs ?? [])
        for source in unapplied where source.url != complete?.url {
            guard !importedBackups.contains(source.identifier) else { continue }
            let snapshot = source.snapshot
            importedBackups.formUnion(snapshot.importedBackupIDs ?? [])
            for document in snapshot.documents {
                if let index = result.documents.firstIndex(where: { $0.id == document.id }) {
                    if importedIDs.contains(document.id),
                       !result.documents[index].text.utf8.elementsEqual(document.text.utf8) {
                        var copy = document
                        copy.id = UUID()
                        copy.url = nil
                        result.documents.append(copy)
                    } else { result.documents[index] = document }
                } else { result.documents.append(document) }
                importedIDs.insert(document.id)
            }
            if let selected = snapshot.selectedID { result.selectedID = selected }
            if let workspace = snapshot.workspace { result.workspace = workspace }
        }
        result.needsStartupRecoveryMerge = false
        importedBackups.formUnion(unapplied.map(\.identifier))
        result.importedBackupIDs = importedBackups.sorted()
        return result
    }

    private func mergeEmergencyIntoLive(_ snapshot: SessionSnapshot) {
        importedBackupIDs.formUnion(snapshot.importedBackupIDs ?? [])
        let urls = snapshot.documents.compactMap(\.url) + (snapshot.workspace.map { [$0.rootURL] } ?? [])
        let leases = requiresFileAuthorization ? fileAccess.acquireBatch(urls) : [:]
        for item in snapshot.documents {
            if let existing = documents.first(where: { $0.id == item.id }) {
                let current = existing.snapshot()
                if current.text.utf8.elementsEqual(item.text.utf8), current.encoding == item.encoding,
                   current.lineEnding == item.lineEnding, current.hasBOM == item.hasBOM { continue }
                // Keep divergent same-ID drafts from independent instances as separate documents.
                var recovered = item
                recovered.id = UUID()
                recovered.url = nil
                let document = restoredDocument(from: recovered, access: item.url.flatMap { leases[$0] })
                attach(document)
                documents.append(document)
            } else {
                let document = restoredDocument(from: item, access: item.url.flatMap { leases[$0] })
                attach(document)
                documents.append(document)
            }
        }
        if workspace.snapshot == nil, let saved = snapshot.workspace { restoreWorkspace(saved, access: leases) }
    }
    private func mergeStartupRecovery(_ recovered: SessionSnapshot) {
        importedBackupIDs.formUnion(recovered.importedBackupIDs ?? [])
        // Startup may have shown a fresh draft while the existing journal was unreadable.
        let liveIDs = Set(documents.map(\.id))
        let missing = recovered.documents.filter { !liveIDs.contains($0.id) }
        let urls = missing.compactMap(\.url) + (recovered.workspace.map { [$0.rootURL] } ?? [])
        let leases = requiresFileAuthorization ? fileAccess.acquireBatch(urls) : [:]
        let recoveredDocuments = missing.map { restoredDocument(from: $0, access: $0.url.flatMap { leases[$0] }) }
        recoveredDocuments.forEach { attach($0) }
        documents = recoveredDocuments + documents
        if workspace.snapshot == nil, let savedWorkspace = recovered.workspace { restoreWorkspace(savedWorkspace, access: leases) }
        if active == nil {
            let recoveredSelection = recovered.selectedID.flatMap { id in
                documents.contains { $0.id == id } ? id : nil
            }
            selectedID = recoveredSelection ?? documents.first?.id
        }
    }
    private func restoreWorkspace(_ saved: WorkspaceSnapshot, access: [URL: Result<FileAccessLease, Error>]) {
        var snapshot = saved
        if case .success(let lease) = access[saved.rootURL] {
            snapshot.rootURL = lease.url
            snapshot.expandedPaths = saved.expandedPaths.map {
                FileManagementService.remap(URL(fileURLWithPath: $0), from: saved.rootURL, to: lease.url).path
            }
        }
        workspace.restore(snapshot)
    }
    private func currentSnapshot() -> SessionSnapshot {
        SessionSnapshot(documents: documents.map { $0.snapshot() }, selectedID: selectedID, workspace: workspace.snapshot,
                        importedBackupIDs: importedBackupIDs.sorted())
    }
    private func attach(_ document: EditorDocument) {
        document.canEdit = { [weak self] in guard let self else { return false }; return !self.sessionTransition }
        document.onChange = { [weak self] document, change in
            guard let self, !self.sessionWriteSuspended,
                  self.documents.contains(where: { $0 === document }) else { return }
            do {
                switch change {
                case .text(let old): self.lastZeroMatch = nil; try self.journal?.edit(document.snapshot(), previousText: old)
                case .metadata: try self.journal?.position(document.snapshot())
                }
            } catch { self.reportSessionFailure(error) }
        }
    }
    private func persistMembership() {
        guard !sessionWriteSuspended, let journal else { return }
        do { try journal.reconcile(currentSnapshot()) }
        catch { reportSessionFailure(error) }
    }
    private func persistWorkspace() {
        guard !sessionWriteSuspended, let journal else { return }
        do { try journal.setWorkspace(workspace.snapshot) }
        catch { reportSessionFailure(error) }
    }
    private func persistSelection() {
        guard !sessionWriteSuspended, let journal else { return }
        do { try journal.select(selectedID) }
        catch { reportSessionFailure(error) }
    }
    @discardableResult
    func createWorkspaceItem(in directory: URL, name: String, isDirectory: Bool) throws -> URL {
        guard requireEditingPermission() else { throw CocoaError(.userCancelled) }
        try validateWorkspacePath(directory, allowRoot: true)
        let result = try FileManagementService.create(in: directory, name: name, isDirectory: isDirectory)
        workspace.refresh()
        return result
    }

    @discardableResult
    func renameWorkspaceItem(_ node: WorkspaceNode, to name: String) throws -> URL {
        guard requireEditingPermission() else { throw CocoaError(.userCancelled) }
        try validateWorkspacePath(node.url)
        let includesDescendants = try FileManagementService.isDirectory(node.url)
        try validateNoPendingOpen(node.url, includesDescendants: includesDescendants)
        try FileManagementService.validateName(name)
        let proposedDestination = node.url.standardizedFileURL.deletingLastPathComponent().appendingPathComponent(name)
        try validateNoPendingOpen(proposedDestination, includesDescendants: includesDescendants)
        let affected = affectedDocuments(node.url, includesDescendants: includesDescendants)
        let affectedIDs = Set(affected.map(\.id))
        let unaffectedPaths = Set(documents.filter { !affectedIDs.contains($0.id) }.compactMap { $0.url?.standardizedFileURL.path })
        for document in affected {
            let proposed = FileManagementService.remap(document.url!, from: node.url, to: proposedDestination)
            guard !unaffectedPaths.contains(proposed.standardizedFileURL.path) else {
                throw FileManagementService.failure("该路径已在另一标签中打开，请选择其他路径。")
            }
        }
        let destination: URL
        do { destination = try FileManagementService.rename(node.url, to: name) }
        catch let failure as FileManagementService.IncompleteRename {
            synchronizeWorkspacePaths(from: node.url, to: failure.recoveryURL, includesDescendants: includesDescendants)
            throw failure
        }
        synchronizeWorkspacePaths(from: node.url, to: destination, includesDescendants: includesDescendants)
        return destination
    }

    private func synchronizeWorkspacePaths(from source: URL, to destination: URL, includesDescendants: Bool) {
        do { try fileAccess.remap(from: source, to: destination) }
        catch { message = fileAuthorizationMessage(error) }
        for document in affectedDocuments(source, includesDescendants: includesDescendants) {
            document.url = FileManagementService.remap(document.url!, from: source, to: destination)
        }
        var seenRecent = Set<URL>()
        recent = recent.compactMap { url in
            let mapped = workspacePathMatches(url, source: source, includesDescendants: includesDescendants)
                ? FileManagementService.remap(url, from: source, to: destination) : url
            return seenRecent.insert(mapped).inserted ? mapped : nil
        }
        MacPadEnvironment.defaults.set(recent.map(\.path), forKey: "recent")
        workspace.remapExpandedPaths(from: source, to: destination)
        persistFileManagementSession()
    }

    @discardableResult
    func trashWorkspaceItem(_ node: WorkspaceNode, confirm: ((EditorDocument) -> Bool)? = nil,
                            trash: (URL) throws -> Void = FileManagementService.trash) throws -> Bool {
        guard requireEditingPermission() else { throw CocoaError(.userCancelled) }
        try validateWorkspacePath(node.url)
        let includesDescendants = try FileManagementService.isDirectory(node.url)
        try validateNoPendingOpen(node.url, includesDescendants: includesDescendants)
        // All decisions precede the filesystem mutation. Saving may move a tab outside the affected folder.
        let initial = affectedDocuments(node.url, includesDescendants: includesDescendants)
        for document in initial where document.isDirty {
            guard confirm?(document) ?? confirmDiscard(document) else { return false }
        }
        try validateNoPendingOpen(node.url, includesDescendants: includesDescendants)
        let affected = affectedDocuments(node.url, includesDescendants: includesDescendants)
        guard requireEditingPermission() else { throw CocoaError(.userCancelled) }
        try trash(node.url)
        do { try fileAccess.remap(from: node.url, to: nil) }
        catch { message = fileAuthorizationMessage(error) }
        let removed = Set(affected.map(\.id))
        let oldIndex = documents.firstIndex { $0.id == selectedID } ?? 0
        for document in affected {
            document.onChange = nil
            document.surface?.textView.delegate = nil
            document.surface = nil
        }
        documents.removeAll { removed.contains($0.id) }
        if let selectedID, removed.contains(selectedID) {
            self.selectedID = documents.isEmpty ? nil : documents[min(oldIndex, documents.count - 1)].id
        }
        recent.removeAll { workspacePathMatches($0, source: node.url, includesDescendants: includesDescendants) }
        MacPadEnvironment.defaults.set(recent.map(\.path), forKey: "recent")
        workspace.remapExpandedPaths(from: node.url, to: nil)
        persistFileManagementSession()
        return true
    }

    private func workspacePathMatches(_ url: URL, source: URL, includesDescendants: Bool) -> Bool {
        includesDescendants ? FileManagementService.contains(url, in: source) : url.standardizedFileURL.path == source.standardizedFileURL.path
    }

    private func affectedDocuments(_ source: URL, includesDescendants: Bool) -> [EditorDocument] {
        documents.filter { document in
            document.url.map { workspacePathMatches($0, source: source, includesDescendants: includesDescendants) } ?? false
        }
    }

    private func validateNoPendingOpen(_ source: URL, includesDescendants: Bool) throws {
        guard !opening.contains(where: { workspacePathMatches($0, source: source, includesDescendants: includesDescendants) }) else {
            throw FileManagementService.failure("文件正在打开，请稍后重试。")
        }
        for document in documents where savingDocumentIDs.contains(document.id) {
            if let path = document.url, workspacePathMatches(path, source: source, includesDescendants: includesDescendants) {
                throw FileManagementService.failure("正在保存，请稍候再执行此操作。")
            }
        }
        if savingTargets.values.contains(where: { workspacePathMatches($0, source: source, includesDescendants: includesDescendants) }) {
            throw FileManagementService.failure("正在保存，请稍候再执行此操作。")
        }

    }

    private func validateWorkspacePath(_ url: URL, allowRoot: Bool = false) throws {
        guard let root = workspace.root?.url, FileManagementService.contains(url, in: root),
              allowRoot || url.standardizedFileURL.path != root.standardizedFileURL.path else {
            throw FileManagementService.failure("请选择工作区内的文件或文件夹。")
        }
        // Resolve the parent only. A selected symbolic link itself remains the operation's target.
        if url.standardizedFileURL.path != root.standardizedFileURL.path {
            guard FileManagementService.contains(url.deletingLastPathComponent().resolvingSymlinksInPath(), in: root) else {
                throw FileManagementService.failure("目标位于工作区之外。")
            }
        }
    }

    private func persistFileManagementSession() {
        guard !sessionWriteSuspended, let journal else { return }
        do { try journal.replaceSession(currentSnapshot()) }
        catch { reportSessionFailure(error) }
        checkpoint()
    }

    private func trashAfterConfirmingSaves(_ node: WorkspaceNode) async throws {
        let descendants = try FileManagementService.isDirectory(node.url)
        let initial = affectedDocuments(node.url, includesDescendants: descendants)
        var consent: [UUID: DocumentSnapshot] = [:]
        for document in initial where document.isDirty {
            guard !savingDocumentIDs.contains(document.id), !sessionTransition else { return }
            guard finishPendingComposition(document) else { return }
            let alert = NSAlert()
            alert.messageText = LF("保存对“%@”的修改？", document.title)
            alert.informativeText = L("选择不保存会放弃当前编辑内容。")
            alert.addButton(withTitle: L("保存"))
            alert.addButton(withTitle: L("取消")); alert.addButton(withTitle: L("不保存"))
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                guard await save(document), !document.isDirty else { return }
            case .alertThirdButtonReturn: break
            default: return
            }
            consent[document.id] = document.snapshot()
        }
        _ = try trashWorkspaceItem(node, confirm: { document in
            guard let accepted = consent[document.id] else { return !document.isDirty }
            return document.url == accepted.url && document.text.utf8.elementsEqual(accepted.text.utf8)
                && document.encoding == accepted.encoding && document.lineEnding == accepted.lineEnding && document.hasBOM == accepted.hasBOM
        })
    }
    func performWorkspaceAction(_ action: WorkspaceAction, node: WorkspaceNode) {
        do {
            switch action {
            case .newFile, .newFolder, .rename:
                let alert = NSAlert()
                alert.messageText = action.title
                alert.addButton(withTitle: L("确定"))
                alert.addButton(withTitle: L("取消"))
                let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
                field.stringValue = action == .rename ? node.url.lastPathComponent : ""
                alert.accessoryView = field
                alert.window.initialFirstResponder = field
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                if action == .rename { try renameWorkspaceItem(node, to: field.stringValue) }
                else {
                    let directory = node.isExpandable ? node.url : node.url.deletingLastPathComponent()
                    let url = try createWorkspaceItem(in: directory, name: field.stringValue, isDirectory: action == .newFolder)
                    if action == .newFile { open(url) }
                }
            case .trash:
                let alert = NSAlert()
                alert.messageText = LF("将“%@”移到废纸篓？", node.url.lastPathComponent)
                alert.informativeText = L("文件夹中的所有内容也会移到废纸篓。")
                alert.addButton(withTitle: L("移到废纸篓"))
                alert.addButton(withTitle: L("取消"))
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                Task { [weak self] in
                    guard let self else { return }
                    do { try await trashAfterConfirmingSaves(node) }
                    catch { self.error = L("文件操作失败。") + "\n" + L(error.localizedDescription) }
                }
            case .reveal:
                try validateWorkspacePath(node.url, allowRoot: true)
                NSWorkspace.shared.activateFileViewerSelecting([node.url])
            case .copyPath:
                try validateWorkspacePath(node.url, allowRoot: true)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(node.url.path, forType: .string)
            case .refresh: workspace.refresh()
            }
        } catch {
            let detail: String
            if let failure = error as? FileManagementService.IncompleteRename {
                detail = LF("重命名未完成，原文件保留在 %@。", failure.recoveryURL.path)
            } else { detail = L(error.localizedDescription) }
            self.error = L("文件操作失败。") + "\n" + L(detail)
            workspace.refresh()
        }
    }

    func presentFind() {
        if let document = active, document.isLargeFile {
            NotificationCenter.default.post(name: Notification.Name("MacPadLargeFind"), object: document.url)
        } else { showFind = true; findPanel.present(state: self) }
    }
    @discardableResult func checkExternalChanges(reader: @escaping @Sendable (URL, Data?) throws -> Bool = {
        try FileSaveService.hasChanged($0, baseline: $1)
    }) -> Task<Void, Never>? {
        guard settings.externalChanges, !sessionTransition, let document = active, !document.isLargeFile,
              !savingDocumentIDs.contains(document.id), let url = document.url else { return nil }
        externalCheckGeneration &+= 1
        let generation = externalCheckGeneration
        let revision = document.diskStateRevision
        let baseline = document.diskData
        return Task {
            do {
                let changed = try await Task.detached {
                    try reader(url, baseline)
                }.value
                guard externalCheckIsCurrent(document, url: url, revision: revision, generation: generation) else { return }
                if changed { message = L("文件已在外部修改。保存前会确认覆盖，也可通过编码菜单重新打开。") }
                else if message == L("文件已在外部修改。保存前会确认覆盖，也可通过编码菜单重新打开。") { message = "" }
            } catch {
                guard externalCheckIsCurrent(document, url: url, revision: revision, generation: generation) else { return }
                message = LF("无法检查文件的外部状态。%@", error.localizedDescription)
            }
        }
    }
    private func externalCheckIsCurrent(_ document: EditorDocument, url: URL, revision: UInt64, generation: UInt64) -> Bool {
        !sessionTransition && active === document && document.url == url && document.diskStateRevision == revision &&
            externalCheckGeneration == generation && !savingDocumentIDs.contains(document.id)
    }
    func checkpoint() {
        guard !sessionWriteSuspended, let journal else { return }
        let generation = sessionGeneration
        sessionQueue.async { [weak self] in
            do { try journal.checkpoint() }
            catch {
                DispatchQueue.main.async {
                    guard let self, self.sessionGeneration == generation else { return }
                    self.reportSessionFailure(error)
                }
            }
        }
    }
    private func isLastZeroMatch(in document: EditorDocument, selection: NSRange, options: SearchOptions) -> Bool {
        guard selection.length == 0, let last = lastZeroMatch else { return false }
        return last.id == document.id && last.options == options && last.range == selection
    }
    func searchStart(in document: EditorDocument, selection: NSRange, options: SearchOptions, backwards: Bool) -> Int {
        if backwards { return selection.location }
        return NSMaxRange(selection) + (isLastZeroMatch(in: document, selection: selection, options: options) ? 1 : 0)
    }
    func selectSearchMatch(_ range: NSRange, in document: EditorDocument, options: SearchOptions, highlights: [NSRange] = []) {
        lastZeroMatch = range.length == 0 ? (document.id, options, range, false) : nil
        revealSearchMatch(range, in: document)
        searchMatchView?.searchMatchRanges = highlights
    }
    private func revealSearchMatch(_ range: NSRange, in document: EditorDocument) {
        searchMatchView?.searchMatchRange = nil
        searchMatchView?.searchMatchRanges = []
        let editor = surface(for: document)
        editor.select(range, searchMatch: true)
        searchMatchView = editor.textView
    }
    /// One owned pipeline for current, open-tab, and directory searches. Awaiting the
    /// cancelled predecessor prevents repeated clicks from accumulating regex workers.
    func cancelSearch() {
        findGeneration += 1
        searchTask?.cancel()
        searchMatchView?.searchMatchRanges = []
        searchIsBusy = false
        searchFeedback = ""
    }
    func isCurrentSearch(_ request: Int) -> Bool {
        request == findGeneration && !Task.isCancelled
    }
    func runSearch(feedback: String, operation: @escaping @MainActor (Int) async throws -> Void) {
        guard !sessionTransition else { return }
        let previous = searchTask
        cancelSearch()
        let request = findGeneration
        searchIsBusy = true
        searchFeedback = feedback
        searchTask = Task { [weak self] in
            await previous?.value
            guard let self, self.isCurrentSearch(request) else { return }
            defer { if self.isCurrentSearch(request) { self.searchIsBusy = false; self.searchTask = nil } }
            do { try await operation(request) }
            catch is CancellationError { }
            catch { if self.isCurrentSearch(request) { self.searchFeedback = L(error.localizedDescription) } }
        }
    }
    func find(backwards: Bool = false) {
        guard let document = active else { return }
        if document.isLargeFile { presentFind(); return }
        if search.query.isEmpty { presentFind(); return }
        let content = document.text
        let options = search
        let selection = surface(for: document).textView.selectedRange()
        let searchFrom = searchStart(in: document, selection: selection, options: options, backwards: backwards)
        runSearch(feedback: L("正在搜索…")) { [self] request in
                let result = try await BackgroundWork.perform {
                    try SearchService.findAndCount(in: content, options: options, from: searchFrom, backwards: backwards, collectMatches: true)
                }
                await self.searchDelivery()
                guard self.isCurrentSearch(request), document.text.utf8.elementsEqual(content.utf8), active?.id == document.id,
                      search == options else { return }
                searchFeedback = LF("共 %ld 个匹配", result.count)
                if let range = result.range {
                    selectSearchMatch(range, in: document, options: options, highlights: result.matches)
                }
        }
    }
    func replace(all: Bool) {
        guard requireEditingPermission() else { return }
        guard let document = active, !document.isLargeFile else { return }
        guard finishPendingComposition(document) else { return }
        let editor = surface(for: document)
        guard !editor.textView.hasMarkedText() else { return }
        let content = document.text
        let options = search
        let selection = editor.textView.selectedRange()
        if !all, isLastZeroMatch(in: document, selection: selection, options: options), lastZeroMatch?.replaced == true {
            find()
            return
        }
        runSearch(feedback: L("正在准备替换预览…")) { [self] request in
                let prepared = try await BackgroundWork.perform { () -> (String, Int, Bool) in
                    if all {
                        let result = try SearchService.replaceAll(in: content, options: options)
                        return (result.text, result.count, true)
                    }
                    let result = try SearchService.findAndCount(in: content, options: options, from: selection.location)
                    guard result.range == selection else { return ("", result.count, false) }
                    return (try SearchService.replacement(in: content, range: selection, options: options), result.count, true)
                }
                await self.searchDelivery()
                guard self.isCurrentSearch(request), active?.id == document.id, document.text.utf8.elementsEqual(content.utf8),
                      search == options, !editor.textView.hasMarkedText(), all || editor.textView.selectedRange() == selection else { return }
                guard prepared.1 > 0 else { searchFeedback = LF("共 %ld 个匹配", 0); return }
                guard prepared.2 else { find(); return }
                guard requireEditingPermission(),
                      editor.replace(all ? NSRange(location: 0, length: (content as NSString).length) : selection, with: prepared.0) else { return }
                searchFeedback = LF("替换 %ld 处", all ? prepared.1 : 1)
                if !all {
                    if selection.length == 0 {
                        lastZeroMatch = (document.id, options, editor.textView.selectedRange(), true)
                    }
                    find()
                }
        }
    }
    func jump() {
        if let document = active, document.isLargeFile, let url = document.url {
            guard let line = UInt64(gotoLine), line > 0 else { message = L("请输入有效行号"); return }
            NotificationCenter.default.post(name: Notification.Name("MacPadLargeJump"), object: url, userInfo: ["line": line])
            showGoto = false
            return
        }
        guard let document = active, let line = Int(gotoLine), line > 0 else { message = L("请输入有效行号"); return }
        let source = document.text as NSString
        var position = 0
        var current = 1
        while current < line && position < source.length {
            position = NSMaxRange(source.lineRange(for: NSRange(location: position, length: 0)))
            current += 1
        }
        guard current == line else { message = L("行号超出文档范围"); return }
        surface(for: document).select(NSRange(location: position, length: 0))
        showGoto = false
    }
    func formatActive() {
        guard requireEditingPermission(), let document = active, !document.isLargeFile else { return }
        guard finishPendingComposition(document) else { return }
        if !surface(for: document).formatSelectionOrDocument() { message = L("当前内容无法安全格式化，原文已保留。") }
    }

    func lineOperation(_ operation: LineOperation) {
        guard requireEditingPermission() else { return }
        guard let document = active, !document.isLargeFile else { return }
        if operation == .compactJoin {
            let editor = surface(for: document)
            guard editor.textView.selectedRanges.count == 1, editor.columnSelection == nil else {
                message = L("请先使用单个文本选区或光标，再执行紧凑合并。")
                return
            }
        }
        guard finishPendingComposition(document) else { return }
        let editor = surface(for: document)
        guard !editor.textView.hasMarkedText() else { return }
        let selection = editor.textView.selectedRange()
        if operation == .compactJoin {
            let edit = TextTools.compactJoinEdit(in: document.text, selection: selection)
            // This operation only removes scalars; equal lengths mean no change and no undo entry.
            guard edit.range.length != edit.replacement.utf16.count,
                  editor.replace(edit.range, with: edit.replacement) else { return }
            editor.select(edit.selection)
            return
        }
        let documentRange = NSRange(location: 0, length: (document.text as NSString).length)
        let scope = selection.length == 0 ? documentRange : selection
        let result = TextTools.apply(operation, to: document.text, selection: scope, tabWidth: settings.tabWidth)
        guard !result.text.utf8.elementsEqual(document.text.utf8),
              editor.replace(documentRange, with: result.text) else { return }
        if selection.length == 0 {
            let updated = result.text as NSString
            let location = selection.location < updated.length
                ? updated.rangeOfComposedCharacterSequence(at: selection.location).location : updated.length
            editor.select(NSRange(location: location, length: 0))
        } else {
            editor.select(result.selection)
        }
    }

    private func finishPendingComposition(_ document: EditorDocument) -> Bool {
        document.finishExternalComposition?()
        guard document.externalCompositionOwner == nil else {
            message = L("请先完成当前输入法组合输入。")
            return false
        }
        return true
    }
}
