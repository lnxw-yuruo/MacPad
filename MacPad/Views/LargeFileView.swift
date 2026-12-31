import SwiftUI

struct LargeFileView: View {
    let url: URL
    var embedded = false
    var initialLine: UInt64 = 1
    var onLineChanged: ((UInt64) -> Void)?
    var theme: RegionPalette? = nil
    var accessLease: FileAccessLease? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var file: MappedLogFile?
    @State private var index: MappedLogIndex?
    @State private var openingTask: Task<Void, Never>?
    @State private var indexTask: Task<Void, Never>?
    @StateObject private var searchRequest = LargeFileSearchRequest()
    @State private var openingID = UUID()
    @State private var indexID = UUID()
    @State private var pendingMatch: (line: UInt64, request: UUID)?
    @State private var line = "1"
    @State private var status = L("正在打开 UTF-8 日志…")
    @State private var indexRunning = false
    @State private var targetLine: UInt64?
    @State private var navigationID = 0
    @State private var restored = false
    @State private var pendingSearchLine: UInt64?
    @State private var showSearch = false
    @State private var searchFeedback = ""

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(url.lastPathComponent).font(.headline)
                Text(L("只读 · UTF-8 虚拟日志查看器")).foregroundStyle(.secondary)
                Spacer()
                if !embedded { Button(L("关闭")) { stop(); dismiss() } }
            }
            HStack {
                TextField(L("行号"), text: $line).frame(width: 110).onSubmit { jump() }
                Button(L("跳转")) { jump() }.disabled(file == nil)
                Button(L("查找与计数…")) { showSearch = true }.disabled(file == nil)
                    .popover(isPresented: $showSearch, arrowEdge: .bottom) { searchPopover }
                Spacer()
            }
            if let file {
                VirtualLogScroll(file: file, index: index, targetLine: targetLine, navigationID: navigationID, theme: theme,
                                 onLineChanged: { value in
                                     if restored || initialLine <= 1 { onLineChanged?(value) }
                                 }, onStatus: { status = L($0) })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    Text(L(file.backendDescription))
                    Spacer()
                    if let index, index.isComplete { Text(LF("%llu 行 · %llu 字节", index.lineCount, file.byteCount)) }
                    else { Text(LF("约 %llu 行 · %llu 字节", file.estimatedLineCount(index: index), file.byteCount)) }
                }.font(.caption).foregroundStyle(.secondary)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if indexRunning {
                HStack {
                    Text(L("后台索引"))
                    ProgressView(value: Double(index?.scannedBytes ?? 0) / Double(max(file?.byteCount ?? 1, 1)))
                    Button(L("取消索引")) { indexTask?.cancel() }
                }.font(.caption)
            } else if file != nil && index?.isComplete != true {
                HStack { Button(L("继续建立索引")) { startIndex() }; Spacer() }
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(embedded ? 0 : 16)
        .frame(minWidth: embedded ? 0 : 900, minHeight: embedded ? 0 : 600)
        .onAppear { open() }
        .onDisappear { stop() }
        .onChange(of: url) { _ in stop(); open() }
        .onChange(of: searchRequest.query) { _ in pendingMatch = nil; searchFeedback = "" }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MacPadLargeFind"))) { note in
            guard (note.object as? URL)?.standardizedFileURL == url.standardizedFileURL else { return }
            showSearch = true
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MacPadLargeJump"))) { note in
            guard (note.object as? URL)?.standardizedFileURL == url.standardizedFileURL,
                  let requested = note.userInfo?["line"] as? UInt64 else { return }
            line = String(requested)
            if index?.isComplete == true { jump() }
            else { pendingSearchLine = requested }
        }
    }

    private var searchPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("大文件精确文本查找")).font(.headline)
            TextField(L("区分大小写的精确文本"), text: $searchRequest.query).onSubmit { search() }
            HStack {
                Button(L("查找下一个")) { search() }.disabled(file == nil || searchRequest.query.isEmpty || searchRequest.searching)
                Button(L("计数")) { countMatches() }.disabled(file == nil || searchRequest.query.isEmpty || searchRequest.searching)
                if searchRequest.searching { Button(L("取消")) { searchRequest.invalidate(); pendingMatch = nil; searchFeedback = L("搜索已取消。") } }
            }
            if searchRequest.searching { ProgressView(value: searchRequest.progress) }
            Text(!searchRequest.feedback.isEmpty ? searchRequest.feedback : (searchFeedback.isEmpty ? L("按 UTF-8 字节精确匹配，计数采用不重叠匹配。") : searchFeedback))
                .font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(width: 420)
    }

    private func open() {
        if file != nil {
            if index?.isComplete != true { startIndex() }
            return
        }
        guard openingTask == nil else { return }
        let request = UUID()
        openingID = request
        let source = url
        let access = accessLease
        openingTask = Task {
            let worker = Task.detached(priority: .userInitiated) {
                defer { withExtendedLifetime(access) {} }
                try Task.checkCancellation()
                let result = try MappedLogFile(url: source)
                _ = try result.viewport(firstLine: 1, count: 60, index: nil)
                return result
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard openingID == request else { return }
                file = result
                status = L("滚动查看 · 双指缩放字体 · 拖选可见行后 ⌘C 复制。行数在索引完成前为估计值。")
                await Task.yield()
                guard openingID == request else { return }
                startIndex()
            } catch {
                guard openingID == request else { return }
                status = error is CancellationError ? L("打开已取消。") : L(error.localizedDescription)
            }
            guard openingID == request else { return }
            openingTask = nil
        }
    }

    private func startIndex() {
        guard let file, !indexRunning else { return }
        indexRunning = true
        let request = UUID()
        indexID = request
        indexTask = Task {
            let worker = Task.detached(priority: .utility) {
                try file.buildIndex { snapshot in
                    Task { @MainActor in
                        guard indexID == request, indexRunning, index?.isComplete != true else { return }
                        index = snapshot
                    }
                }
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard indexID == request else { return }
                index = result
                if let match = pendingMatch, searchRequest.isCurrent(match.request) {
                    pendingSearchLine = match.line
                }
                pendingMatch = nil
                if let pendingSearchLine {
                    line = String(pendingSearchLine)
                    self.pendingSearchLine = nil
                    jump()
                    restored = true
                } else if !restored && initialLine > 1 {
                    targetLine = min(max(initialLine, 1), result.lineCount)
                    navigationID += 1
                }
                restored = true
            } catch {
                guard indexID == request else { return }
                status = error is CancellationError ? L("后台索引已取消，可继续滚动查看，行数暂为估计值。") : L(error.localizedDescription)
            }
            guard indexID == request else { return }
            indexRunning = false
            indexTask = nil
        }
    }

    private func jump() {
        guard let requested = UInt64(line), requested > 0, let file else { status = L("请输入有效行号。"); return }
        if let index, index.isComplete, requested > index.lineCount { status = L("行号超出日志范围。"); return }
        if requested > file.estimatedLineCount(index: index) { status = L("索引完成后可跳转至该行。"); return }
        targetLine = requested
        navigationID += 1
        status = index?.isComplete == true ? LF("已跳转至第 %llu 行。", requested) : L("正在按估计行号定位，后台索引完成后可精确定位。")
    }

    private func search() {
        guard let file, !searchRequest.query.isEmpty, !searchRequest.searching else { return }
        searchFeedback = ""
        let literal = searchRequest.query
        let offset = searchRequest.offset
        let snapshot = index ?? MappedLogIndex(checkpoints: [.init(byteOffset: file.contentStart, line: 1)],
                                               lineCount: 1, scannedBytes: file.contentStart, isComplete: false)
        searchRequest.start { progress in
            guard let range = try file.find(literal: literal, fromByteOffset: offset, progress: progress) else { return .missing }
            return .match(range, try file.lineNumber(atByteOffset: range.lowerBound, index: snapshot))
        } onResult: { result in
            switch result {
            case .match(let range, let number):
                if index?.isComplete == true {
                    targetLine = number
                    navigationID += 1
                    status = LF("匹配位于第 %llu 行，字节 %llu。", number, range.lowerBound)
                } else {
                    pendingMatch = (number, searchRequest.requestID)
                    status = LF("匹配位于第 %llu 行，字节 %llu，索引完成后自动定位。", number, range.lowerBound)
                }
            case .missing:
                pendingMatch = nil
                status = L("后续内容没有匹配，再次搜索将从文件开头开始。")
            case .count: break
            }
            searchFeedback = status
        }
    }

    private func countMatches() {
        guard let file, !searchRequest.query.isEmpty, !searchRequest.searching else { return }
        searchFeedback = L("正在扫描计数…")
        let literal = searchRequest.query
        searchRequest.start { progress in .count(try file.count(literal: literal, progress: progress)) } onResult: { _ in }
    }

    private func stop() {
        openingID = UUID()
        indexID = UUID()
        openingTask?.cancel()
        indexTask?.cancel()
        openingTask = nil
        indexTask = nil
        searchRequest.invalidate()
        indexRunning = false
        file = nil
        index = nil
        pendingSearchLine = nil
        pendingMatch = nil
        targetLine = nil
        restored = false
        searchFeedback = ""
    }
}
