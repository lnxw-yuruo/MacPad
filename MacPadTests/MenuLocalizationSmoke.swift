import AppKit

// Keep the test independent of the full editor and its syntax engine.
enum MacPadEnvironment {
    static let defaults = UserDefaults(suiteName: "MacPad.MenuLocalizationSmoke")!
}

@main
struct MenuLocalizationSmoke {
    final class DynamicDelegate: NSObject, NSMenuDelegate {
        var updates = 0
        func menuNeedsUpdate(_ menu: NSMenu) { updates += 1 }
    }
    final class ImmutableMenuItem: NSMenuItem {
        override func accessibilityTitle() -> String? { "拷贝" }
    }
    final class EditingTarget: NSObject, NSMenuItemValidation {
        var canEdit = true
        var pasteCount = 0
        @objc func paste(_ sender: Any?) { pasteCount += 1 }
        func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { canEdit }
    }
    final class SettingsTarget: NSObject {
        var opens = 0
        @objc func showSettingsWindow(_ sender: Any?) { opens += 1 }
    }
    @MainActor static func main() {
        precondition(interfaceLanguageIdentifier("de") == "de", "explicit German selection must resolve to de")
        precondition(interfaceLanguageIdentifier("de-DE") == "de")
        precondition(interfaceLanguageIdentifier("de-AT") == "de")
        precondition(interfaceLanguageIdentifier("de-CH") == "de")
        precondition(interfaceLanguageIdentifier("fr") == "en")
        if CommandLine.arguments.contains("-AppleLanguages") {
            precondition(Locale.preferredLanguages.first?.hasPrefix("de") == true, "test process must use German system preferences")
        }
        if Locale.preferredLanguages.first?.hasPrefix("de") == true {
            precondition(interfaceLanguageIdentifier("system") == "de", "system German must resolve to de")
            MacPadEnvironment.defaults.set("system", forKey: "interfaceLanguage")
            precondition(L("保存") == "Sichern", "system German must load German resources")
        }
        _ = NSApplication.shared
        let root = NSMenu()
        let appItem = NSMenuItem(title: "MacPad", action: nil, keyEquivalent: "")
        appItem.submenu = NSMenu(title: "MacPad")
        root.addItem(appItem)
        let settingsTarget = SettingsTarget()
        let settings = ImmutableMenuItem(title: "设置…", action: #selector(SettingsTarget.showSettingsWindow(_:)), keyEquivalent: ",")
        settings.target = settingsTarget
        settings.keyEquivalentModifierMask = .command
        settings.tag = 101
        appItem.submenu!.addItem(settings)
        let fileItem = NSMenuItem(title: "OS File", action: nil, keyEquivalent: "")
        fileItem.submenu = NSMenu(title: "OS File")
        fileItem.submenu?.addItem(NSMenuItem(title: "New", action: Selector(("menuAction:")), keyEquivalent: "n"))
        root.addItem(fileItem)
        NSApp.mainMenu = root
        let edit = NSMenu(title: "OS Edit")
        let editItem = NSMenuItem(title: "OS Edit", action: nil, keyEquivalent: "")
        editItem.submenu = edit
        root.addItem(editItem)
        let dynamicDelegate = DynamicDelegate()
        edit.delegate = dynamicDelegate
        let undo = NSMenuItem(title: "Undo Typing", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(undo)
        let target = NSObject()
        let copy = NSMenuItem(title: "OS Copy", action: Selector(("copy:")), keyEquivalent: "c")
        copy.target = target
        copy.isEnabled = false
        copy.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(copy)
        let viewItem = NSMenuItem(title: "OS View", action: nil, keyEquivalent: "")
        viewItem.submenu = NSMenu(title: "OS View")
        viewItem.submenu?.addItem(NSMenuItem(title: "Wrap", action: Selector(("menuAction:")), keyEquivalent: ""))
        root.addItem(viewItem)
        let window = NSMenu(title: "OS Window")
        let windowItem = NSMenuItem(title: "OS Window", action: nil, keyEquivalent: "")
        windowItem.submenu = window
        root.addItem(windowItem)
        window.addItem(NSMenuItem(title: "OS Minimize", action: Selector(("performMiniaturize:")), keyEquivalent: "m"))
        window.addItem(NSMenuItem(title: "OS Full Screen", action: Selector(("toggleFullScreen:")), keyEquivalent: "f"))
        let windowCommands: [(String, String, String, String)] = [
            ("miniaturizeAll:", "全部最小化", "Minimize All", "すべてをしまう"),
            ("zoomAll:", "全部缩放", "Zoom All", "すべてを拡大/縮小"),
            ("_zoomFill:", "填充", "Fill", "画面全体に表示"),
            ("_zoomCenter:", "居中", "Center", "中央に配置"),
            ("_zoomLeft:", "左侧", "Left", "左"),
            ("_zoomRight:", "右侧", "Right", "右"),
            ("_zoomTop:", "顶部", "Top", "上"),
            ("_zoomBottom:", "底部", "Bottom", "下"),
            ("_zoomTopLeft:", "左上", "Top Left", "左上"),
            ("_zoomTopRight:", "右上", "Top Right", "右上"),
            ("_zoomBottomLeft:", "左下", "Bottom Left", "左下"),
            ("_zoomBottomRight:", "右下", "Bottom Right", "右下"),
            ("_zoomLeftAndRight:", "左侧与右侧", "Left & Right", "左と右"),
            ("_zoomLeftThreeUp:", "左侧与四等分", "Left & Quarters", "左と4分割"),
            ("_zoomRightAndLeft:", "右侧与左侧", "Right & Left", "右と左"),
            ("_zoomRightThreeUp:", "右侧与四等分", "Right & Quarters", "右と4分割"),
            ("_zoomTopAndBottom:", "顶部与底部", "Top & Bottom", "上と下"),
            ("_zoomTopThreeUp:", "顶部与四等分", "Top & Quarters", "上と4分割"),
            ("_zoomBottomAndTop:", "底部与顶部", "Bottom & Top", "下と上"),
            ("_zoomBottomThreeUp:", "底部与四等分", "Bottom & Quarters", "下と4分割"),
            ("_zoomQuarters:", "四等分", "Quarters", "4分割"),
            ("_zoomUntile:", "恢复上一个大小", "Return to Previous Size", "前のサイズに戻す"),
            ("_tileLeft:", "屏幕左侧", "Left of Screen", "画面左側"),
            ("_tileRight:", "屏幕右侧", "Right of Screen", "画面右側"),
            ("_removeWindowFromStageManagerSet:", "从组中移除窗口", "Remove Window from Set", "ウインドウをセットから削除"),
            ("alternateArrangeInFront:", "排在前面", "Arrange in Front", "ウインドウを整理"),
            ("moveTabToNewWindow:", "将标签页移到新窗口", "Move Tab to New Window", "タブを新しいウインドウに移動")
        ]
        let layout = NSMenu(title: "移动与调整大小")
        let layoutRoot = NSMenuItem(title: "移动与调整大小", action: nil, keyEquivalent: "")
        layoutRoot.submenu = layout
        window.addItem(layoutRoot)
        let sectionTitles = [("二等分", "Halves", "2分割"), ("四等分", "Quarters", "4分割"), ("排列", "Arrange", "配置")]
        let sections = sectionTitles.map { values -> NSMenuItem in
            let header = NSMenuItem(title: values.0, action: nil, keyEquivalent: "")
            header.isEnabled = false
            return header
        }
        var mappedWindowItems: [NSMenuItem] = []
        let sectionCommands = ["_zoomLeft:": 0, "_zoomTopLeft:": 1, "_zoomLeftAndRight:": 2]
        for (action, title, _, _) in windowCommands {
            if let section = sectionCommands[action] { layout.addItem(sections[section]) }
            let item = NSMenuItem(title: title, action: NSSelectorFromString(action), keyEquivalent: "")
            item.identifier = NSUserInterfaceItemIdentifier(action)
            item.target = target
            item.isEnabled = false
            item.state = .on
            layout.addItem(item)
            mappedWindowItems.append(item)
        }
        let tile = NSMenu(title: "")
        tile.addItem(NSMenuItem(title: "屏幕左侧", action: NSSelectorFromString("_tileLeft:"), keyEquivalent: ""))
        let tileRoot = NSMenuItem(title: "全屏幕平铺", action: nil, keyEquivalent: "")
        tileRoot.submenu = tile
        window.addItem(tileRoot)
        let overview = NSMenuItem(title: "显示所有标签页", action: NSSelectorFromString("toggleTabOverview:"), keyEquivalent: "\\")
        viewItem.submenu!.addItem(overview)
        let immutableMinimize = ImmutableMenuItem(title: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        immutableMinimize.tag = 88
        window.addItem(immutableMinimize)
        let document = NSMenuItem(title: "Copy", action: Selector(("makeKeyAndOrderFront:")), keyEquivalent: "")
        window.addItem(document)
        let namedWindow = NSMenuItem(title: "四等分", action: #selector(NSWindow.makeKeyAndOrderFront(_:)), keyEquivalent: "")
        window.addItem(namedWindow)
        let nativeMenu = NSMenu(title: "Native fixture")
        nativeMenu.autoenablesItems = false
        let nativeRoot = NSMenuItem(title: "Native fixture", action: nil, keyEquivalent: "")
        nativeRoot.submenu = nativeMenu
        root.addItem(nativeRoot)
        let editingTarget = EditingTarget()
        let immutable = ImmutableMenuItem(title: "OS Paste", action: #selector(EditingTarget.paste(_:)), keyEquivalent: "v")
        immutable.target = editingTarget
        immutable.identifier = NSUserInterfaceItemIdentifier("paste:")
        immutable.keyEquivalentModifierMask = [.command, .option]
        immutable.tag = 42
        immutable.representedObject = target
        nativeMenu.addItem(immutable)
        for (language, editTitle, copyTitle) in [("en", "Edit", "Copy"), ("ja", "編集", "コピー"), ("de", "Bearbeiten", "Kopieren"), ("zh-Hans", "编辑", "拷贝"), ("en", "Edit", "Copy")] {
            MacPadEnvironment.defaults.set(language, forKey: "interfaceLanguage")
            #if MENU_LOCALIZATION_IMPLEMENTED
            MenuLocalization.shared.refresh(root)
            #endif
            if language == "de" {
                precondition(L("保存") == "Sichern")
                precondition(LF("行 %ld，列 %ld", 12, 3) == "Z. 12, Sp. 3")
                precondition(LF("保存对“%@”的修改？", "Beispiel.txt") == "Änderungen an „Beispiel.txt“ sichern?")
            }
            precondition(editItem.title == editTitle, "default top menu did not follow application language")
            let systemSettings = appItem.submenu!.item(withTag: 101)!
            precondition(appItem.submenu!.items.filter { $0.keyEquivalent == "," }.count == 1)
            precondition(systemSettings.accessibilityTitle() == L("设置…"), "system settings entry must follow application language")
            precondition(systemSettings.target === settingsTarget && systemSettings.action == settings.action)
            let native = nativeMenu.item(withTag: 42)!
            precondition(!(native is ImmutableMenuItem), "immutable semantic menu item was not replaced")
            precondition(native.accessibilityTitle() == L("粘贴"), "native accessible command label did not follow language")
            precondition(native.action == immutable.action && native.target === editingTarget)
            precondition(native.keyEquivalent == "v" && native.keyEquivalentModifierMask == [.command, .option])
            precondition(native.representedObject as? NSObject === target && native.identifier == immutable.identifier)
            precondition(fileItem.title == L("文件"), "SwiftUI File menu did not translate")
            precondition(viewItem.title == L("显示"), "SwiftUI View menu did not translate")
            precondition(windowItem.title == L("窗口"), "Window menu was mistaken for View")
            for (index, values) in windowCommands.enumerated() {
                let expected = language == "de" ? L(values.1) : language == "en" ? values.2 : language == "ja" ? values.3 : values.1
                let item = mappedWindowItems[index]
                precondition(item.title == expected, "untranslated dynamic window action \(values.0)")
                precondition(item.action == NSSelectorFromString(values.0) && item.target === target && !item.isEnabled && item.state == .on)
            }
            precondition(layoutRoot.title == L("移动与调整大小") && tileRoot.title == L("全屏幕平铺"))
            for (index, values) in sectionTitles.enumerated() {
                let expected = language == "de" ? L(values.0) : language == "en" ? values.1 : language == "ja" ? values.2 : values.0
                precondition(sections[index].title == expected && !sections[index].isEnabled, "layout section language mismatch")
            }
            precondition(overview.title == (language == "de" ? "Alle Tabs einblenden" : language == "en" ? "Show All Tabs" : language == "ja" ? "すべてのタブを表示" : "显示所有标签页"))
            precondition(window.item(withTag: 88)?.accessibilityTitle() == L("最小化"), "cached native window command label was not replaced")
            precondition(namedWindow.title == "四等分", "window name must remain user content")
            precondition(undo.title == LF("撤销 %@", "Typing"), "Undo action name was lost")
            precondition(copy.accessibilityTitle() == copyTitle, "accessible menu title did not follow language")
            precondition(copy.accessibilityLabel() == copyTitle, "accessible menu label did not follow language")
            precondition(copy.title == copyTitle, "default command did not follow application language")
            precondition(copy.target === target && copy.action == Selector(("copy:")))
            precondition(copy.keyEquivalent == "c" && copy.keyEquivalentModifierMask == [.command, .shift] && !copy.isEnabled)
            precondition(document.title == "Copy", "dynamic window title was rewritten")
        }
        #if MENU_LOCALIZATION_IMPLEMENTED
        let settingsKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                          timestamp: 0, windowNumber: 0, context: nil, characters: ",",
                                          charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43)!
        precondition(appItem.submenu!.performKeyEquivalent(with: settingsKey) && settingsTarget.opens == 1,
                     "native settings shortcut must reach its original target once")
        for (index, section) in sections.enumerated() { section.title = "Opaque section \(index)" }
        MenuLocalization.shared.refresh(root)
        precondition(sections.map(\.title) == ["Halves", "Quarters", "Arrange"], "layout headers must follow command identity across system languages")
        editingTarget.canEdit = false
        MenuLocalization.shared.refresh(root)
        precondition(nativeMenu.item(withTag: 42)?.isEnabled == false, "read-only responder validation was ignored")
        editingTarget.canEdit = true
        MenuLocalization.shared.preflightKeyEquivalent(in: root)
        precondition(nativeMenu.item(withTag: 42)?.isEnabled == true, "key preflight did not enable changed responder")
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .option],
                                  timestamp: 0, windowNumber: 0, context: nil, characters: "v",
                                  charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9)!
        precondition(nativeMenu.performKeyEquivalent(with: key), "native shortcut was not dispatched")
        precondition(editingTarget.pasteCount == 1, "native shortcut did not reach original target")
        let paste = NSMenuItem(title: "OS Paste", action: Selector(("paste:")), keyEquivalent: "v")
        edit.addItem(paste)
        edit.delegate?.menuNeedsUpdate?(edit)
        precondition(dynamicDelegate.updates == 1, "original menu delegate was not called")
        precondition(paste.title == "Paste", "new system command was not translated on opening")
        MenuLocalization.shared.refresh(root)
        precondition(copy.title == "Copy")
        MenuLocalization.shared.start()
        copy.title = "拷贝"
        precondition(copy.title == "Copy", "AppKit validation retitling must be corrected synchronously")
        #endif
        MacPadEnvironment.defaults.removePersistentDomain(forName: "MacPad.MenuLocalizationSmoke")
        print("Menu localization smoke passed")
    }
}
