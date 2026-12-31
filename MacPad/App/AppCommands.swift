import SwiftUI
import AppKit

struct AppCommands: Commands {
    @ObservedObject var state: AppState
    @ObservedObject var settings: EditorSettings
    private var canEditActive: Bool {
        state.canEditActive
    }
    private var joinShortcut: KeyboardShortcut? {
        let shortcut = FixedCommandShortcut.joinLines.shortcut
        let configured = settings.shortcuts.values.compactMap(ShortcutConfiguration.parse)
        // Older preferences may already assign Cmd+J to another command.
        return configured.contains(shortcut) ? nil : shortcut
    }
    private var compareShortcut: KeyboardShortcut? {
        let shortcut = FixedCommandShortcut.compareFiles.shortcut
        let configured = settings.shortcuts.values.compactMap(ShortcutConfiguration.parse)
        return configured.contains(shortcut) ? nil : shortcut
    }
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(L("新建"), action: state.newDocument).keyboardShortcut(settings.shortcut("new"))
            Button(L("打开…"), action: state.openPanel).keyboardShortcut(settings.shortcut("open"))
            Button(L("打开文件夹…"), action: state.openFolderPanel).keyboardShortcut(FixedCommandShortcut.openFolder.shortcut)
            Menu(L("最近打开")) {
                ForEach(state.recent, id: \.self) { url in Button(url.lastPathComponent) { state.open(url) }.help(url.path) }
            }
            Divider()
            Button(L("文件对比…")) { state.presentComparison() }.keyboardShortcut(compareShortcut)
        }
        CommandGroup(replacing: .saveItem) {
            Button(L("保存")) { state.saveActive() }.keyboardShortcut(settings.shortcut("save"))
            Button(L("另存为…")) { state.saveActive(asNew: true) }.keyboardShortcut(settings.shortcut("saveAs"))
            Button(L("全部保存"), action: state.saveAll).keyboardShortcut(FixedCommandShortcut.saveAll.shortcut)
            Button(L("关闭标签")) {
                if let window = NSApp.keyWindow, window.delegate is FileComparisonWindowController {
                    window.performClose(nil)
                } else if let active = state.active { state.close(active) }
            }.keyboardShortcut(settings.shortcut("close"))
            Menu(L("编码与换行符")) {
                Menu(L("以指定编码打开…")) {
                    ForEach(TextEncoding.allCases, id: \.self) { encoding in Button(encoding.displayName) { state.openWithEncoding(encoding) } }
                }
                Menu(L("转换编码")) {
                    ForEach(TextEncoding.allCases, id: \.self) { encoding in
                        Button(encoding.displayName) {
                            guard state.requireEditingPermission(), let document = state.active, !document.isLargeFile else { return }
                            document.encoding = encoding
                            document.hasBOM = [.utf8BOM, .utf16LE, .utf16BE].contains(encoding)
                        }.disabled(!canEditActive)
                    }
                }
                ForEach(LineEnding.allCases, id: \.self) { ending in
                    Button(ending.displayName) { if state.requireEditingPermission(), state.active?.isLargeFile == false { state.active?.lineEnding = ending } }
                        .disabled(!canEditActive)
                }
            }
        }
        CommandGroup(after: .pasteboard) {
            Menu(L("行操作")) {
                Button(L("复制行")) { state.lineOperation(.duplicate) }.keyboardShortcut(FixedCommandShortcut.duplicateLine.shortcut)
                Button(L("上移行")) { state.lineOperation(.moveUp) }.keyboardShortcut(FixedCommandShortcut.moveLineUp.shortcut)
                Button(L("下移行")) { state.lineOperation(.moveDown) }.keyboardShortcut(FixedCommandShortcut.moveLineDown.shortcut)
                Button(L("合并行")) { state.lineOperation(.join) }.keyboardShortcut(joinShortcut)
                Button(L("紧凑合并（清除空白）")) { state.lineOperation(.compactJoin) }
                    .help(L("删除选区内的所有空白（未选中时处理全文），包括字符串内部的实际空白。"))
                Button(L("删除空白行")) { state.lineOperation(.removeBlank) }
                Button(L("删除重复行")) { state.lineOperation(.removeDuplicates) }
                Button(L("行排序")) { state.lineOperation(.sortAscending) }
            }.disabled(!canEditActive)
            Button(L("格式化当前内容")) { state.formatActive() }.disabled(!canEditActive)
            Button(L("列编辑…")) { state.showColumnEdit = true }.disabled(!canEditActive)
        }
        CommandMenu(L("搜索")) {
            Button(L("查找、替换与计数…")) { state.presentFind() }.keyboardShortcut(settings.shortcut("find"))
            Button(L("替换…")) { state.presentFind() }.keyboardShortcut(settings.shortcut("replace"))
            Button(L("查找下一个")) { state.find() }.keyboardShortcut(settings.shortcut("next"))
            Button(L("查找上一个")) { state.find(backwards: true) }.keyboardShortcut(settings.shortcut("previous"))
            Button(L("选中所有相同文本")) {
                guard let document = state.active, !document.isLargeFile else { return }
                let editor = state.surface(for: document)
                let selection = editor.textView.selectedRange()
                guard selection.length > 0 else { return }
                var options = SearchOptions()
                options.query = (document.text as NSString).substring(with: selection)
                options.caseSensitive = true
                do { editor.textView.selectedRanges = try SearchService.matches(in: document.text, options: options, limit: 10_000).map { NSValue(range: $0) } }
                catch { state.error = error.localizedDescription }
            }
            Button(L("跳转行…")) { state.showGoto = true }.keyboardShortcut(settings.shortcut("goto"))
        }
        CommandGroup(after: .toolbar) {
            Button(L("切换侧栏"), action: state.toggleSidebar).keyboardShortcut(FixedCommandShortcut.sidebar.shortcut)
                .disabled(state.workspace.root == nil)
            Toggle(L("自动换行"), isOn: $settings.wrap)
            Toggle(L("行号"), isOn: $settings.lineNumbers)
            Toggle(L("空白字符"), isOn: $settings.invisibles)
            Button(L("下一个标签")) { state.selectRelative(1) }.keyboardShortcut(FixedCommandShortcut.nextTab.shortcut)
            Button(L("上一个标签")) { state.selectRelative(-1) }.keyboardShortcut(FixedCommandShortcut.previousTab.shortcut)
            Divider()
            Button(L("放大")) { settings.fontSize = min(48, settings.fontSize + 1) }.keyboardShortcut(FixedCommandShortcut.zoomIn.shortcut)
            Button(L("缩小")) { settings.fontSize = max(8, settings.fontSize - 1) }.keyboardShortcut(FixedCommandShortcut.zoomOut.shortcut)
            Button(L("默认字号")) { settings.fontSize = 13 }.keyboardShortcut(FixedCommandShortcut.resetZoom.shortcut)
            Picker(L("外观"), selection: $settings.appearance) {
                Text(L("跟随系统")).tag("system"); Text(L("浅色")).tag("light"); Text(L("深色")).tag("dark")
            }
        }
        CommandMenu(L("代码语言")) {
            ForEach(AppState.languages, id: \.self) { language in
                Button(language) { state.active?.language = language; state.active?.surface?.scheduleHighlight() }
            }
        }
    }
}
