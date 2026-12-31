import AppKit

/// Updates AppKit-owned labels in place so command routing and editor identity survive.
@MainActor
final class MenuLocalization: NSObject {
    static let shared = MenuLocalization()
    private var observers: [NSObjectProtocol] = []
    private var delegates: [ObjectIdentifier: MenuDelegate] = [:]
    private var refreshPending = false
    private var isRefreshing = false
    private var keyMonitor: Any?

    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name("MacPadInterfaceLanguageChanged"), NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                // Validation can retitle commands during AppKit event tracking.
                // Correct those changes synchronously before the menu is painted.
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if notification.name == NSMenu.didAddItemNotification {
                        self.scheduleRefresh()
                    } else if let menu = NSApp.mainMenu {
                        self.refresh(menu)
                    }
                }
            })
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.preflightKeyEquivalent() }
            return event
        }
        scheduleRefresh()
    }

    /// Menu tracking is skipped for keyboard commands. Validate native replacements
    /// against the current responder before AppKit dispatches a key equivalent.
    func preflightKeyEquivalent(in menu: NSMenu? = nil) {
        guard let menu = menu ?? NSApp.mainMenu else { return }
        for item in menu.items {
            if !menu.autoenablesItems, let command = item as? NativeCommandItem {
                command.validateCommand()
            }
            if let submenu = item.submenu { preflightKeyEquivalent(in: submenu) }
        }
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshPending = false
            if let menu = NSApp.mainMenu {
                self.refresh(menu)
            }
        }
    }

    func refresh(_ menu: NSMenu) {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        delegates = delegates.filter { $0.value.menu != nil }
        refreshTree(menu)
    }

    private func refreshTree(_ menu: NSMenu) {
        attach(to: menu)
        for (index, source) in menu.items.enumerated() {
            let item = nativeCommand(source, in: menu, at: index)
            if let title = Self.commandTitle(for: item) ?? Self.windowLayoutSectionTitle(for: item, in: menu) {
                Self.setTitle(title, for: item)
            }
            if let submenu = item.submenu {
                if let key = Self.menuKey(for: item, in: menu) {
                    let title = L(key)
                    Self.setTitle(title, for: item)
                    if submenu.title != title { submenu.title = title }
                }
                refreshTree(submenu)
            }
        }
    }

    private static let nativeActions: Set<String> = [
        "undo:", "redo:", "cut:", "copy:", "paste:", "delete:", "selectAll:",
        "performMiniaturize:", "performZoom:", "arrangeInFront:", "toggleFullScreen:",
        "showSettingsWindow:", "showPreferencesWindow:"
    ]

    /// SwiftUI's standard-command subclass can expose its original semantic title
    /// through accessibility even after its AppKit title changes. Native items keep
    /// the label and responder-chain command in one representation.
    private func nativeCommand(_ source: NSMenuItem, in menu: NSMenu, at index: Int) -> NSMenuItem {
        guard let action = source.action,
              Self.nativeActions.contains(NSStringFromSelector(action)) else { return source }
        if let item = source as? NativeCommandItem {
            if !menu.autoenablesItems { item.validateCommand() }
            return item
        }
        guard type(of: source) != NSMenuItem.self else { return source }
        let item = NativeCommandItem(title: source.title, action: action, keyEquivalent: source.keyEquivalent)
        item.target = source.target
        item.identifier = source.identifier
        item.keyEquivalentModifierMask = source.keyEquivalentModifierMask
        item.isEnabled = source.isEnabled
        item.state = source.state
        item.tag = source.tag
        item.representedObject = source.representedObject
        item.isHidden = source.isHidden
        item.isAlternate = source.isAlternate
        item.indentationLevel = source.indentationLevel
        item.image = source.image
        item.onStateImage = source.onStateImage
        item.offStateImage = source.offStateImage
        item.mixedStateImage = source.mixedStateImage
        item.toolTip = source.toolTip
        item.allowsKeyEquivalentWhenHidden = source.allowsKeyEquivalentWhenHidden
        menu.removeItem(at: index)
        menu.insertItem(item, at: index)
        if !menu.autoenablesItems { item.validateCommand() }
        return item
    }

    private final class NativeCommandItem: NSMenuItem {
        @MainActor func validateCommand() {
            guard let action,
                  let responder = NSApp.target(forAction: action, to: target, from: self) else {
                setEnabled(false)
                return
            }
            if let validator = responder as? NSMenuItemValidation {
                setEnabled(validator.validateMenuItem(self))
            } else if let validator = responder as? NSUserInterfaceValidations {
                setEnabled(validator.validateUserInterfaceItem(self))
            } else {
                setEnabled(true)
            }
        }
        private func setEnabled(_ enabled: Bool) {
            if isEnabled != enabled { isEnabled = enabled }
        }
    }

    private static func setTitle(_ title: String, for item: NSMenuItem) {
        if item.title != title { item.title = title }
        // SwiftUI menu items cache their accessible title separately from NSMenuItem.title.
        item.setAccessibilityTitle(title)
        item.setAccessibilityLabel(title)
    }

    private func attach(to menu: NSMenu) {
        let identity = ObjectIdentifier(menu)
        if let proxy = delegates[identity], menu.delegate === proxy { return }
        let proxy = MenuDelegate(menu: menu, original: menu.delegate, owner: self)
        delegates[identity] = proxy
        menu.delegate = proxy
    }

    private static func menuKey(for item: NSMenuItem, in parent: NSMenu) -> String? {
        guard let submenu = item.submenu else { return nil }
        // AppKit identifiers are independent of the current display language.
        let identifier = item.identifier?.rawValue ?? ""
        if let key = menuIdentifiers[identifier] { return key }
        if identifier == "_NSMenuItemAutoFillIdentifier" { return "自动填充" }
        if submenu === NSApp.servicesMenu { return "服务" }
        if submenu === NSApp.windowsMenu { return "窗口" }
        if parent === NSApp.mainMenu {
            // MacPad replaces File and View commands with SwiftUI menuAction: closures.
            // Their slots remain stable in this application scene.
            if parent.index(of: item) == 1 { return "文件" }
            if parent.index(of: item) == 3 { return "显示" }
        }
        let actions = Set(submenu.items.compactMap { $0.action.map(NSStringFromSelector) })
        if actions.contains("_zoomLeft:") { return "移动与调整大小" }
        if actions.contains("_tileLeft:") { return "全屏幕平铺" }
        if parent === NSApp.mainMenu || parent.supermenu == nil {
            if actions.contains("terminate:") { return nil } // Application name remains MacPad.
            if actions.contains("performClose:") || actions.contains("saveDocument:") { return "文件" }
            if actions.contains("copy:") || actions.contains("undo:") { return "编辑" }
            if actions.contains("performMiniaturize:") { return "窗口" }
            if actions.contains("toggleFullScreen:") { return "显示" }
            if actions.contains("showHelp:") { return "帮助" }
        }
        if actions.contains("startSpeaking:") { return "语音" }
        if actions.contains("checkSpelling:") || actions.contains("showGuessPanel:") { return "拼写与语法" }
        if actions.contains("orderFrontSubstitutionsPanel:") { return "替换功能" }
        if actions.contains("uppercaseWord:") { return "文本转换" }
        return nil
    }

    private static func windowLayoutSectionTitle(for item: NSMenuItem, in menu: NSMenu) -> String? {
        // AppKit's anonymous layout headers are identified by the following
        // command, so their original system language does not affect matching.
        guard item.action == nil, !item.isEnabled, !item.isSeparatorItem,
              menu.items.contains(where: { $0.action == NSSelectorFromString("_zoomLeft:") }),
              let index = menu.items.firstIndex(where: { $0 === item }),
              let nextAction = menu.items.dropFirst(index + 1).first(where: { !$0.isSeparatorItem })?.action else { return nil }
        let keys = [
            "_zoomLeft:": "二等分", "_zoomTopLeft:": "四等分", "_zoomLeftAndRight:": "排列"
        ]
        return keys[NSStringFromSelector(nextAction)].map(L)
    }

    private static func commandTitle(for item: NSMenuItem) -> String? {
        guard let action = item.action else { return nil }
        let selector = NSStringFromSelector(action)
        let window = (item.target as? NSWindow) ?? NSApp.keyWindow
        if selector == "toggleFullScreen:" {
            return L(window?.styleMask.contains(.fullScreen) == true ? "退出全屏幕" : "进入全屏幕")
        }
        if selector == "toggleTabBar:" {
            return L(window?.tabGroup?.isTabBarVisible == true ? "隐藏标签栏" : "显示标签栏")
        }
        if selector == "toggleTabOverview:" {
            return L(window?.tabGroup?.isOverviewVisible == true ? "退出标签页概览" : "显示所有标签页")
        }
        if selector == "undo:" || selector == "redo:" {
            let isUndo = selector == "undo:"
            let responder = (NSApp.target(forAction: action, to: item.target, from: item) as? NSResponder)
            let manager = responder?.undoManager
            let actionName = isUndo ? manager?.undoActionName : manager?.redoActionName
            if let actionName, !actionName.isEmpty {
                return LF(isUndo ? "撤销 %@" : "重做 %@", actionName)
            }
            // A menu fixture or an unattached responder may carry a dynamic label.
            // Preserve its action name while changing only the localized command.
            let prefixes = isUndo ? ["Undo ", "撤销 ", "取り消す "] : ["Redo ", "重做 ", "やり直す "]
            if let prefix = prefixes.first(where: { item.title.hasPrefix($0) }) {
                return LF(isUndo ? "撤销 %@" : "重做 %@", String(item.title.dropFirst(prefix.count)))
            }
            // German puts the action name before the command. Preserve it when
            // switching away from German or when AppKit supplies a German label.
            let suffix = isUndo ? " widerrufen" : " wiederholen"
            if item.title.hasSuffix(suffix) {
                return LF(isUndo ? "撤销 %@" : "重做 %@", String(item.title.dropLast(suffix.count)))
            }
        }
        guard let key = commandKeys[selector] else { return nil }
        return key.contains("%@") ? LF(key, "MacPad") : L(key)
    }

    private static let menuIdentifiers = [
        "_NSFileMenu": "文件", "_NSEditMenu": "编辑", "_NSViewMenu": "显示",
        "_NSWindowMenu": "窗口", "_NSHelpMenu": "帮助"
    ]

    private static let commandKeys = [
        "orderFrontStandardAboutPanel:": "关于 %@", "showSettingsWindow:": "设置…", "showPreferencesWindow:": "设置…",
        "hide:": "隐藏 %@", "hideOtherApplications:": "隐藏其他", "unhideAllApplications:": "全部显示", "terminate:": "退出 %@",
        "performClose:": "关闭窗口", "printDocument:": "打印…", "runPageLayout:": "页面设置…",
        "undo:": "撤销", "redo:": "重做", "cut:": "剪切", "copy:": "拷贝", "paste:": "粘贴",
        "pasteAsPlainText:": "粘贴并匹配样式", "pasteAndMatchStyle:": "粘贴并匹配样式", "delete:": "删除", "selectAll:": "全选",
        "toggleFullScreen:": "进入全屏幕", "performMiniaturize:": "最小化", "performZoom:": "缩放窗口",
        "miniaturizeAll:": "全部最小化", "zoomAll:": "全部缩放",
        "_zoomFill:": "填充", "_zoomCenter:": "居中",
        "_zoomLeft:": "左侧", "_zoomRight:": "右侧", "_zoomTop:": "顶部", "_zoomBottom:": "底部",
        "_zoomTopLeft:": "左上", "_zoomTopRight:": "右上", "_zoomBottomLeft:": "左下", "_zoomBottomRight:": "右下",
        "_zoomLeftAndRight:": "左侧与右侧", "_zoomLeftThreeUp:": "左侧与四等分",
        "_zoomRightAndLeft:": "右侧与左侧", "_zoomRightThreeUp:": "右侧与四等分",
        "_zoomTopAndBottom:": "顶部与底部", "_zoomTopThreeUp:": "顶部与四等分",
        "_zoomBottomAndTop:": "底部与顶部", "_zoomBottomThreeUp:": "底部与四等分",
        "_zoomQuarters:": "四等分", "_zoomUntile:": "恢复上一个大小",
        "_tileLeft:": "屏幕左侧", "_tileRight:": "屏幕右侧",
        "_removeWindowFromStageManagerSet:": "从组中移除窗口", "alternateArrangeInFront:": "排在前面",
        "arrangeInFront:": "前置全部窗口", "showHelp:": "MacPad 帮助",
        "showGuessPanel:": "显示拼写与语法", "checkSpelling:": "立即检查文稿", "toggleContinuousSpellChecking:": "键入时检查拼写",
        "toggleGrammarChecking:": "随拼写检查语法", "toggleAutomaticSpellingCorrection:": "自动纠正拼写",
        "orderFrontSubstitutionsPanel:": "显示替换功能", "toggleSmartInsertDelete:": "智能拷贝与粘贴",
        "toggleAutomaticQuoteSubstitution:": "智能引号", "toggleAutomaticDashSubstitution:": "智能破折号",
        "toggleAutomaticLinkDetection:": "智能链接", "toggleAutomaticDataDetection:": "数据检测器",
        "toggleAutomaticTextReplacement:": "文本替换", "uppercaseWord:": "变为大写", "lowercaseWord:": "变为小写",
        "capitalizeWord:": "首字母大写", "startSpeaking:": "开始朗读", "stopSpeaking:": "停止朗读",
        "_handleInsertFromContactsCommand:": "联系人…",
        "_handleInsertFromPasswordsCommand:": "密码…",
        "_handleInsertFromCreditCardsCommand:": "信用卡…",
        "startDictation:": "开始听写…", "orderFrontCharacterPalette:": "表情与符号", "showAllTabs:": "显示所有标签页", "toggleTabBar:": "显示标签栏",
        "mergeAllWindows:": "合并所有窗口", "selectNextTab:": "显示下一个标签页", "selectPreviousTab:": "显示上一个标签页",
        "moveTabToNewWindow:": "将标签页移到新窗口"
    ]

    /// Forward every existing delegate method, including dynamic menu population.
    private final class MenuDelegate: NSObject, NSMenuDelegate {
        weak var menu: NSMenu?
        weak var original: NSMenuDelegate?
        weak var owner: MenuLocalization?
        init(menu: NSMenu, original: NSMenuDelegate?, owner: MenuLocalization) {
            self.menu = menu
            self.original = original
            self.owner = owner
        }
        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || original?.responds(to: selector) == true
        }
        override func forwardingTarget(for selector: Selector!) -> Any? {
            original?.responds(to: selector) == true ? original : super.forwardingTarget(for: selector)
        }
        func menuNeedsUpdate(_ menu: NSMenu) {
            original?.menuNeedsUpdate?(menu)
            owner?.refresh(menu)
        }
        func menuWillOpen(_ menu: NSMenu) {
            original?.menuWillOpen?(menu)
            owner?.refresh(menu)
        }
    }
}
