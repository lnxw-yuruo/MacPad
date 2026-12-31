import SwiftUI
import AppKit

@MainActor
struct FindReplaceView: View {
    @ObservedObject var state: AppState
    @ObservedObject var settings: EditorSettings
    init(state: AppState, scope: String = "current", directoryResults: DirectorySearchReport? = nil) {
        self.state = state
        self.settings = state.settings
        self._scope = State(initialValue: scope)
        self._directoryResults = State(initialValue: directoryResults)
    }
    @FocusState private var queryFocused: Bool
    @State private var scope = "current"
    @State private var directory: URL?
    @State private var suffixes = ""
    @State private var directoryResults: DirectorySearchReport?
    @State private var progress = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Picker(L("范围"), selection: $scope) {
                    Text(L("当前文档")).tag("current")
                    Text(L("全部已打开标签")).tag("open")
                    Text(L("指定目录")).tag("directory")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("findScope")
                .disabled(state.searchIsBusy)

                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Text(L("查找")).frame(width: 64, alignment: .trailing)
                        TextField(L("文本或正则表达式"), text: $state.search.query)
                            .focused($queryFocused)
                            .onSubmit { find() }
                            .accessibilityIdentifier("findQuery")
                    }
                    HStack(spacing: 12) {
                        Text(L("替换为")).frame(width: 64, alignment: .trailing)
                        TextField(L("替换内容，正则可使用 $1 捕获组"), text: $state.search.replacement)
                            .accessibilityIdentifier("findReplacement")
                    }
                }
                .textFieldStyle(.roundedBorder)
                .disabled(state.searchIsBusy)

                HStack(spacing: 14) {
                    Toggle(L("区分大小写"), isOn: $state.search.caseSensitive)
                    Toggle(L("全词"), isOn: $state.search.wholeWord)
                    Toggle(L("正则表达式"), isOn: $state.search.regularExpression)
                    Toggle(L("循环查找"), isOn: $state.search.wrapAround)
                }
                .toggleStyle(.checkbox)
                .disabled(state.searchIsBusy)

                if scope == "directory" {
                    Divider()
                    HStack(spacing: 10) {
                        Button(L("选择目录…"), action: chooseDirectory).disabled(state.searchIsBusy)
                        Text(directory?.path ?? L("请选择搜索目录"))
                            .lineLimit(1).truncationMode(.middle).help(directory?.path ?? "")
                            .foregroundStyle(.secondary)
                    }
                    TextField(L("后缀过滤，例如 txt, log, java；留空搜索所有文本文件"), text: $suffixes)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityIdentifier("findExtensions")
                        .disabled(state.searchIsBusy)
                    Text(L("目录替换将跳过已打开的文件，已打开的内容可选择“全部已打开标签”替换。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)

            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if state.searchIsBusy { ProgressView().controlSize(.small) }
                    Text(feedback).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .accessibilityIdentifier("searchFeedback")
                    Spacer(minLength: 0)
                    if state.searchIsBusy {
                        Button(L("取消")) { cancel(); state.searchFeedback = L("操作已取消") }
                    }
                }
                .frame(minHeight: 18, alignment: .leading)
                HStack(spacing: 8) {
                    if scope != "directory" { Button(L("上一个")) { find(backwards: true) } }
                    Button(L("计数"), action: count)
                    Spacer(minLength: 8)
                    if scope == "current" { Button(L("替换")) { state.replace(all: false) } }
                    Button(scope == "directory" ? L("预览并替换全部…") : L("替换全部…"), action: replaceAll)
                    Button(scope == "directory" ? L("查找") : L("查找下一个")) { find() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("findNext")
                }
                .disabled(state.searchIsBusy || state.search.query.isEmpty || (scope == "directory" && directory == nil))
            }
            .padding(16)

            if scope == "directory", let report = directoryResults, !report.results.isEmpty {
                Divider()
                List(report.results) { result in
                    Button {
                        state.openResult(result.url, range: result.range)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(LF("%@ · 第 %ld 行", result.url.lastPathComponent, result.line)).fontWeight(.medium)
                            Text(result.preview).font(.system(.caption, design: .monospaced)).lineLimit(1)
                            Text(result.url.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.plain)
                }
                .accessibilityIdentifier("findResults")
                .frame(minHeight: 140)
            }
        }
        .controlSize(.regular)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { queryFocused = true; reportLayout() }
        .onDisappear(perform: cancel)
        .onExitCommand { state.findPanel.close() }
        .onChange(of: settings.interfaceLanguage) { _ in state.findPanel.window?.title = L("查找、替换与计数") }
        .onChange(of: state.showFind) { if !$0 { cancel(); queryFocused = false } else { queryFocused = true } }
        .onChange(of: scope) { _ in cancel(); directoryResults = nil; state.searchFeedback = ""; reportLayout() }
        .onChange(of: state.search) { _ in progress = 0; directoryResults = nil }
        .onChange(of: suffixes) { _ in cancel(); directoryResults = nil }
        .onChange(of: directory) { _ in cancel(); directoryResults = nil }
        .onChange(of: directoryResults?.results.count ?? 0) { _ in reportLayout() }
    }

    private var feedback: String {
        if scope == "directory", state.searchIsBusy, progress > 0 { return LF("已搜索 %ld 个文件", progress) }
        if !state.searchFeedback.isEmpty { return state.searchFeedback }
        if scope == "directory" { return directory?.path ?? L("请选择搜索目录") }
        if scope == "open" { return L("全部已打开标签") }
        return state.active?.title ?? L("当前文档")
    }

    private func reportLayout() {
        state.findPanel.updateLayout(scope: scope, hasResults: !(directoryResults?.results.isEmpty ?? true))
    }

    private var filter: [String] { suffixes.components(separatedBy: CharacterSet(charactersIn: ",; \t\n")) }
    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if state.rememberUserSelection(url) { directory = url }
        }
    }
    private func find(backwards: Bool = false) {
        if scope == "directory" { searchDirectory() }
        else if scope == "open" { state.findAllOpen(backwards: backwards) }
        else { state.find(backwards: backwards) }
    }
    private func count() {
        if scope == "directory" { countDirectory() }
        else if scope == "open" { state.countAllOpenMatches() }
        else { state.countCurrentMatches() }
    }
    private func replaceAll() {
        if scope == "directory" { replaceDirectory() }
        else if scope == "open" { state.replaceAllOpenMatches() }
        else { state.replace(all: true) }
    }
    private func cancel() {
        state.cancelSearch()
        progress = 0
    }
    private func searchDirectory() {
        guard let directory else { return }
        cancel()
        let options = state.search
        let suffixes = filter
        progress = 0
        directoryResults = nil
        state.searchFeedback = L("正在搜索…")
        state.runSearch(feedback: state.searchFeedback) { id in
            let scoped = directory.startAccessingSecurityScopedResource()
            defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
            do {
                let report = try await DirectorySearchService.search(directory: directory, options: options, suffixes: suffixes) { value in
                    Task { @MainActor in if state.isCurrentSearch(id) { progress = value } }
                }
                guard state.isCurrentSearch(id) else { return }
                directoryResults = report
                state.searchFeedback = LF(report.truncated ? "至少 %ld 个匹配 · %ld 个文件 · 跳过 %ld 个文件 · 结果达到 1,000 条上限" : "%ld 个匹配 · %ld 个文件 · 跳过 %ld 个文件", report.results.count, report.scannedFiles, report.skippedFiles)
            } catch {
                guard state.isCurrentSearch(id) else { return }
                state.searchFeedback = error is CancellationError ? L("搜索已取消") : L(error.localizedDescription)
            }
        }
    }
    private func countDirectory() {
        guard let directory else { return }
        cancel()
        let options = state.search
        let suffixes = filter
        progress = 0
        state.searchFeedback = L("正在计数…")
        state.runSearch(feedback: state.searchFeedback) { id in
            let scoped = directory.startAccessingSecurityScopedResource()
            defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
            do {
                let count = try await WorkspaceSearchService.countDirectory(directory: directory, options: options, suffixes: suffixes)
                guard state.isCurrentSearch(id) else { return }
                state.searchFeedback = LF("共 %ld 个匹配 · %ld 个匹配文件 · 跳过 %ld 个文件", count.matches, count.files, count.skippedFiles)
            } catch {
                guard state.isCurrentSearch(id) else { return }
                state.searchFeedback = error is CancellationError ? L("计数已取消") : L(error.localizedDescription)
            }
        }
    }
    private func replaceDirectory() {
        guard state.requireEditingPermission() else { return }
        guard let directory else { return }
        cancel()
        let options = state.search
        let suffixes = filter
        let excluded = Set(state.documents.compactMap(\.url))
        directoryResults = nil
        progress = 0
        state.searchFeedback = L("正在准备目录替换预览…")
        state.runSearch(feedback: state.searchFeedback) { id in
            let scoped = directory.startAccessingSecurityScopedResource()
            defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
            do {
                let plan = try await WorkspaceSearchService.prepareDirectory(directory: directory, options: options, suffixes: suffixes, excluding: excluded)
                guard state.isCurrentSearch(id), !Task.isCancelled, state.showFind else { return }
                state.searchFeedback = LF("预览共 %ld 个匹配 · %ld 个文件 · 跳过 %ld 个文件 · 排除 %ld 个已打开文件", plan.matchCount, plan.files.count, plan.skippedFiles, plan.excludedOpenFiles)
                guard !plan.files.isEmpty else { return }
                let alert = NSAlert()
                alert.messageText = LF("将目录中 %ld 个文件的 %ld 处匹配写入磁盘？", plan.files.count, plan.matchCount)
                alert.informativeText = L("目录替换后可从外部备份恢复。文件写入前会重新核对内容，变化的文件将跳过。") + "\n\n" + plan.files.prefix(10).map { LF("%@（%ld 处）", $0.url.path, $0.count) }.joined(separator: "\n") + (plan.files.count > 10 ? "\n…" : "")
                alert.addButton(withTitle: L("取消"))
                alert.addButton(withTitle: L("替换并保存"))
                guard alert.runModal() == .alertSecondButtonReturn, state.isCurrentSearch(id), state.showFind else { return }
                guard state.requireEditingPermission() else { return }
                let result = await WorkspaceSearchService.apply(plan, excluding: Set(state.documents.compactMap(\.url)),
                    writePermission: { await MainActor.run { !state.sessionTransition && state.isCurrentSearch(id) } })
                guard state.isCurrentSearch(id) else { return }
                state.searchFeedback = LF("已保存 %ld 个文件，替换 %ld 处 · 失败或跳过 %ld 项", result.replacedFiles, result.replacements, result.failures.count)
                if !result.failures.isEmpty { state.error = result.failures.prefix(20).joined(separator: "\n\n") }
            } catch {
                guard state.isCurrentSearch(id) else { return }
                state.searchFeedback = error is CancellationError ? L("操作已取消") : L(error.localizedDescription)
            }
        }
    }
}
