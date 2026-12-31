import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct MainWindowView: View {
    @ObservedObject var state: AppState
    @ObservedObject var settings: EditorSettings
    @State private var dragged: UUID?
    @State private var tabContentEnd = CGFloat.greatestFiniteMagnitude
    private var chrome: RegionPalette {
        settings.palette(for: .chrome, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
    }
    private var sidebar: RegionPalette {
        settings.palette(for: .sidebar, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
    }
    private var editorPalette: RegionPalette {
        settings.palette(for: .editor, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
    }

    var body: some View {
        VStack(spacing: 0) {
            if settings.toolbar {
                HStack(spacing: 16) {
                    Button(action: state.newDocument) { Image(systemName: "doc.badge.plus") }.help(L("新建 ⌘N"))
                    Button(action: state.openPanel) { Image(systemName: "folder") }.help(L("打开 ⌘O"))
                    Button(action: state.openFolderPanel) { Image(systemName: "folder.badge.plus") }.help(L("打开文件夹…"))
                    if state.workspace.root != nil {
                        Button(action: state.toggleSidebar) { Image(systemName: "sidebar.left") }.help(L("切换侧栏"))
                    }
                    Button { state.saveActive() } label: { Image(systemName: "square.and.arrow.down") }.help(L("保存 ⌘S"))
                    Divider().frame(height: 16)
                    Button { state.presentFind() } label: { Image(systemName: "magnifyingglass") }.help(L("查找与替换 ⌘F"))
                    Toggle(isOn: $settings.wrap) { Image(systemName: "text.word.spacing") }.toggleStyle(.button).help(L("自动换行"))
                    Spacer()
                }
                .buttonStyle(.borderless).padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color(nsColor: chrome.background))
                .zIndex(2)
                Divider()
            }
            HSplitView {
                if state.workspace.root != nil && state.workspace.sidebarVisible {
                    WorkspaceSidebarView(workspace: state.workspace, openFile: { state.open($0) },
                                         manageFile: { state.performWorkspaceAction($0, node: $1) }, palette: sidebar)
                        .frame(minWidth: 160, idealWidth: 220, maxWidth: 380)
                }
                VStack(spacing: 0) {
                    GeometryReader { geometry in
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 0) {
                                ForEach(state.documents) { document in
                                    TabItem(document: document, selected: state.selectedID == document.id,
                                            select: { state.selectedID = document.id }, close: { state.close(document) }, palette: chrome)
                                    .contextMenu {
                                        Button(L("保存")) { Task { _ = await state.save(document) } }
                                        Button(L("另存为…")) { Task { _ = await state.save(document, saveAs: true) } }
                                        Divider()
                                        Button(L("关闭其他标签")) { state.closeOthers(document) }
                                        Button(L("关闭右侧标签")) { state.closeOthers(document, rightOnly: true) }
                                        Divider()
                                        Button(L("文件对比…")) { state.presentComparison() }
                                        if let url = document.url { Button(L("在 Finder 中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                                    }
                                    .onDrag { dragged = document.id; return NSItemProvider(object: document.id.uuidString as NSString) }
                                    .onDrop(of: [.text], isTargeted: nil) { _ in
                                        guard let dragged, let from = state.documents.firstIndex(where: { $0.id == dragged }),
                                              let to = state.documents.firstIndex(where: { $0.id == document.id }) else { return false }
                                        state.reorderTab(from: from, to: to)
                                        self.dragged = nil
                                        return true
                                    }
                                }
                                Button(action: state.newDocument) { Image(systemName: "plus") }.buttonStyle(.borderless).padding(10)
                                    .background(GeometryReader { button in
                                        Color.clear.preference(key: TabContentEndKey.self,
                                                               value: button.frame(in: .named("documentTabBar")).maxX)
                                    })
                                    .accessibilityIdentifier("newDocumentTabButton")
                            }
                        }
                        .coordinateSpace(name: "documentTabBar")
                        .onPreferenceChange(TabContentEndKey.self) { tabContentEnd = $0 }
                        .overlay(alignment: .trailing) {
                            TabBarEmptyArea(interfaceLanguage: settings.interfaceLanguage, action: state.newDocument)
                                .frame(width: max(0, geometry.size.width - tabContentEnd), height: geometry.size.height)
                        }
                    }
                    .frame(height: 34)
                    .background(Color(nsColor: chrome.background))
                    .clipped()
                    .zIndex(1)
                    Divider()
                    if let document = state.active {
                        if document.isLargeFile, let url = document.url {
                            LargeFileView(url: url, embedded: true, initialLine: document.largeLine,
                                          onLineChanged: { document.largeLine = $0 }, theme: editorPalette,
                                          accessLease: document.fileAccessLease)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .layoutPriority(1)
                                .clipped()
                                .id(document.id)
                        } else {
                            EditorContainerView(document: document, state: state, settings: settings)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .layoutPriority(1)
                                .clipped()
                                .id(document.id)
                            Divider()
                            StatusBarView(document: document, settings: settings)
                        }
                    } else {
                        VStack(spacing: 14) {
                            Text(L("没有打开的文档")).foregroundStyle(.secondary)
                            HStack(spacing: 12) {
                                Button(L("新建文档"), action: state.newDocument).accessibilityIdentifier("newDocumentEmpty")
                                Button(L("打开文件…"), action: state.openPanel)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .foregroundColor(Color(nsColor: editorPalette.foreground))
                        .background(Color(nsColor: editorPalette.background))
                    }
                }
                .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
            .clipped()
            if let issue = state.sessionIssue {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                    Text(L("自动会话已暂停")).lineLimit(1).help(issue)
                    Spacer(minLength: 0)
                    Button(L("重试")) { Task { _ = await state.retrySessionSavingAsync() } }.disabled(state.sessionTransition)
                    Button(L("导出草稿…")) { Task { _ = await state.exportSessionForExitAsync() } }
                }
                .font(.caption).padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.orange.opacity(0.14))
                .accessibilityIdentifier("sessionIssue")
            }
            if !state.message.isEmpty {
                HStack { Text(state.message).font(.caption); Spacer(); Button { state.message = "" } label: { Image(systemName: "xmark") }.buttonStyle(.borderless) }
                    .padding(.horizontal, 10).padding(.vertical, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundColor(Color(nsColor: chrome.foreground))
        .background(Color(nsColor: chrome.background))
        .overlay(alignment: .bottomTrailing) {
            if state.sessionTransition || !state.savingDocumentIDs.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L(state.sessionTransition ? "正在保存会话…" : "正在保存文件…"))
                        .font(.caption).lineLimit(1)
                    if !state.sessionTransition { Button(L("取消保存")) { state.cancelSaves() } }
                }
                .padding(8)
                .background(Color(nsColor: chrome.background))
                .cornerRadius(6)
                .shadow(radius: 2)
                .padding(6)
                .accessibilityIdentifier("saveProgress")
            }
        }
        .environment(\.colorScheme, chrome.colorScheme)
        .preferredColorScheme(settings.appearance == "dark" ? .dark : settings.appearance == "light" ? .light : nil)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in
                        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { state.openFolder(url) }
                        else { state.openFromUser(url) }
                    } }
                }
            }
            return true
        }
        .alert("MacPad", isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })) {
            Button(L("好"), role: .cancel) { state.error = nil }
        } message: { Text(state.error ?? "") }
        .sheet(isPresented: $state.showGoto) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L("跳转到行")).font(.headline)
                TextField(L("行号"), text: $state.gotoLine).onSubmit { state.jump() }
                HStack { Spacer(); Button(L("取消")) { state.showGoto = false }; Button(L("跳转")) { state.jump() }.keyboardShortcut(.defaultAction) }
            }.padding(20).frame(width: 300)
        }
        .sheet(isPresented: $state.showColumnEdit) {
            if let document = state.active { ColumnEditView(document: document, state: state) }
        }
        .sheet(isPresented: $state.showPrivacy) {
            PrivacyView(state: state)
        }
        .onChange(of: state.showComparison) { requested in
            guard requested else { return }
            state.showComparison = false
            FileComparisonWindowController.shared.present(state: state, settings: settings)
        }
    }
}

private struct TabContentEndKey: PreferenceKey {
    static let defaultValue = CGFloat.greatestFiniteMagnitude
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct TabBarEmptyArea: NSViewRepresentable {
    var interfaceLanguage: String
    var action: () -> Void

    func makeNSView(context: Context) -> EmptyView {
        let view = EmptyView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityIdentifier("newDocumentTabBarEmptyArea")
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: EmptyView, context: Context) {
        view.action = action
        view.setAccessibilityLabel(L("新建文档"))
        view.toolTip = L("双击新建文档")
    }

    final class EmptyView: NSView {
        var action: () -> Void = {}

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { action() }
        }

        override func accessibilityPerformPress() -> Bool {
            action()
            return true
        }
    }
}

struct TabItem: View {
    @ObservedObject var document: EditorDocument
    var selected: Bool
    var select: () -> Void
    var close: () -> Void
    var palette: RegionPalette? = nil
    private var selectedBackground: NSColor {
        guard let palette else { return .textBackgroundColor }
        return palette.background.blended(withFraction: 0.08, of: palette.foreground) ?? palette.background
    }
    var body: some View {
        HStack(spacing: 7) {
            if document.isDirty { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
            Text(document.title).lineLimit(1)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }.buttonStyle(.borderless).accessibilityLabel(LF("关闭 %@", document.title))
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .foregroundColor(palette.map { Color(nsColor: $0.foreground) })
        .background(selected ? Color(nsColor: selectedBackground) : Color.clear)
        .overlay(alignment: .bottom) { if selected { Rectangle().fill(Color.accentColor).frame(height: 2) } }
        .contentShape(Rectangle()).onTapGesture(perform: select).help(document.url?.path ?? document.title)
    }
}

struct EditorContainerView: NSViewRepresentable {
    @ObservedObject var document: EditorDocument
    var state: AppState
    @ObservedObject var settings: EditorSettings
    func makeNSView(context: Context) -> EditorHostView {
        let surface = state.surface(for: document)
        let attachment = surface.beginAttachment()
        let host = EditorHostView(scrollView: surface.scrollView) { _ in
            if state.selectedID == document.id, let window = surface.textView.window {
                if window.isKeyWindow || NSApp.keyWindow == nil { window.makeFirstResponder(surface.textView) }
                else { window.initialFirstResponder = surface.textView }
            }
            surface.restoreViewport(to: attachment.offset, attachment: attachment.id)
        }
        surface.textView.setAccessibilityIdentifier("editor")
        return host
    }
    func updateNSView(_ view: EditorHostView, context: Context) { state.surface(for: document).apply(settings) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EditorHostView, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}

struct StatusBarView: View {
    @ObservedObject var document: EditorDocument
    @ObservedObject var settings: EditorSettings
    private var palette: RegionPalette {
        settings.palette(for: .chrome, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
    }
    private var languagePicker: some View {
        Picker(L("语言"), selection: $document.language) {
            ForEach(AppState.languages, id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().frame(width: 105)
        .onChange(of: document.language) { _ in document.surface?.scheduleHighlight() }
    }
    private var diagnosticHelp: String {
        switch document.jsonDiagnosticState {
        case .result(.invalid(let d)):
            return LF("JSON：%@，行 %ld，列 %ld", L(d.reason.localizationKey), d.line, d.column)
        case .result(.skipped(let reason)):
            return L("实时校验已暂停") + "：" + L(reason.localizationKey)
        case .result(.valid): return L("JSON 语法有效")
        default: return L("正在校验 JSON…")
        }
    }
    @ViewBuilder private func diagnosticStatus(compact: Bool) -> some View {
        if document.language == "JSON" {
            if case .result(.invalid(let d)) = document.jsonDiagnosticState {
                Button { document.surface?.jumpToJSONDiagnostic() } label: {
                    Label(compact ? "\(d.line):\(d.column)" : LF("JSON 错误 %ld:%ld", d.line, d.column), systemImage: "exclamationmark.circle")
                        .lineLimit(1)
                }
                .buttonStyle(.plain).foregroundColor(.red)
                .help(diagnosticHelp).accessibilityLabel(diagnosticHelp)
                .accessibilityHint(L("跳转到 JSON 错误"))
            } else {
                Text(compact ? diagnosticSymbol : diagnosticHelp)
                    .lineLimit(1).help(diagnosticHelp).accessibilityLabel(diagnosticHelp)
            }
        }
    }
    private var diagnosticSymbol: String {
        switch document.jsonDiagnosticState {
        case .result(.valid): return "JSON ✓"
        case .result(.skipped): return "JSON ⏸"
        default: return "JSON …"
        }
    }
    var body: some View {
        let position = document.lineAndColumn
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(LF("行 %ld，列 %ld", position.0, position.1))
                Text(LF("已选择 %ld", document.selection.length))
                Spacer(minLength: 8)
                Text(document.encoding.displayName)
                Text(document.lineEnding.displayName)
                diagnosticStatus(compact: false)
                languagePicker
                Text(LF(settings.spaces ? "空格 %ld" : "Tab %ld", settings.tabWidth))
            }
            HStack(spacing: 8) {
                Text(LF("行 %ld，列 %ld", position.0, position.1))
                Spacer(minLength: 0)
                Text(document.encoding.displayName)
                diagnosticStatus(compact: true)
                languagePicker
            }
        }
        .font(.system(size: 11).monospacedDigit()).foregroundColor(Color(nsColor: palette.secondary))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Color(nsColor: palette.background))
        .environment(\.colorScheme, palette.colorScheme)
    }
}

struct WindowAccessor: NSViewRepresentable {
    let state: AppState
    let onClaim: () -> Void
    func makeNSView(context: Context) -> AttachmentView { AttachmentView() }
    func updateNSView(_ view: AttachmentView, context: Context) {
        view.configure = { attached in
            configure(attached)
        }
        view.scheduleConfiguration()
    }

    private func configure(_ view: AttachmentView) {
        guard let window = view.window else { return }
        let palette = state.settings.palette(for: .chrome, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
        window.appearance = palette.appearance
        window.backgroundColor = palette.background
        window.titlebarAppearsTransparent = state.settings.theme.chrome.backgroundHex != nil
        guard view.configuredWindow !== window, let delegate = AppDelegate.current else { return }
        view.configuredWindow = window
        guard delegate.claimMainWindow(window) else { return }
        let suffix = MacPadEnvironment.testRoot.map { "-" + $0.lastPathComponent } ?? ""
        let name = "MacPadMainWindow" + suffix
        window.setFrameAutosaveName(name)
        window.setFrameUsingName(name)
        window.delegate = delegate
        WindowGeometry.fit(window)
        onClaim()
    }

    final class AttachmentView: NSView {
        weak var configuredWindow: NSWindow?
        var configure: ((AttachmentView) -> Void)?
        private var scheduled = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleConfiguration()
        }

        func scheduleConfiguration() {
            guard !scheduled, window != nil else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.scheduled = false
                self.configure?(self)
            }
        }
    }
}
