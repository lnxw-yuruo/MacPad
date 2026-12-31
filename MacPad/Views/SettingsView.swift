import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: EditorSettings
    @ObservedObject var updates: DirectUpdateManager = DirectUpdateManager()
    @State private var shortcuts: [String: String] = [:]
    @State private var shortcutError = ""
    private var installedVersionDescription: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return LF("当前版本：%@（构建 %@）", version, build)
    }
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 20) {
            Form {
            Picker(L("界面语言"), selection: $settings.interfaceLanguage) {
                Text(L("跟随系统")).tag("system")
                Text(L("简体中文")).tag("zh-Hans")
                Text(L("English")).tag("en")
                Text(L("日本語")).tag("ja")
                Text("Deutsch").tag("de")
            }.accessibilityIdentifier("interfaceLanguage")
            Picker(L("默认界面外观"), selection: $settings.appearance) {
                Text(L("跟随系统")).tag("system"); Text(L("浅色")).tag("light"); Text(L("深色")).tag("dark")
            }.accessibilityIdentifier("appearance")
            Text(L("用于设置、弹窗和跟随默认外观的区域，不会更改独立配色。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            Form {
                Text(installedVersionDescription)
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("installedVersion")
                if updates.available {
                    Toggle(L("自动检查更新"), isOn: Binding(get: { updates.automaticallyChecksForUpdates }, set: { updates.setAutomaticallyChecksForUpdates($0) }))
                    Button(L("检查更新…")) { updates.checkForUpdates() }
                        .disabled(!updates.canCheckForUpdates)
                }
            }
            RegionColorSettingsView(settings: settings)
                .frame(maxWidth: .infinity)
            ComparisonDifferenceColorSettingsView(settings: settings)

            TextHighlightColorSettingsView(settings: settings)
                .frame(maxWidth: .infinity)
            Form {
            TextField(L("字体名称"), text: $settings.fontName)
            Slider(value: $settings.fontSize, in: 8...32, step: 1) { Text(LF("字号 %ld", Int(settings.fontSize))) }
            Slider(value: $settings.lineSpacing, in: 0...12, step: 1) { Text(LF("行间距 %ld", Int(settings.lineSpacing))) }
            Stepper(LF("Tab 宽度 %ld", settings.tabWidth), value: $settings.tabWidth, in: 1...16)
            Toggle(L("Tab 转空格"), isOn: $settings.spaces)
            Toggle(L("自动缩进"), isOn: $settings.autoIndent)
            Toggle(L("自动换行"), isOn: $settings.wrap)
            Toggle(L("显示行号"), isOn: $settings.lineNumbers)
            Toggle(L("显示空白字符"), isOn: $settings.invisibles)
            Toggle(L("当前行高亮"), isOn: $settings.currentLine)
            Toggle(L("显示工具栏"), isOn: $settings.toolbar)
            Toggle(L("启动时恢复会话"), isOn: $settings.restoreSession)
            DisclosureGroup(L("快捷键")) {
                ForEach(ShortcutConfiguration.definitions) { definition in
                    TextField(L(definition.title), text: Binding(get: { shortcuts[definition.id] ?? definition.value }, set: { shortcuts[definition.id] = $0 }))
                }
                Text(shortcutError).font(.caption).foregroundStyle(.red)
                Button(L("应用快捷键")) {
                    if let error = ShortcutConfiguration.validate(shortcuts) { shortcutError = error }
                    else { settings.shortcuts = shortcuts; shortcutError = "" }
                }
            }
            Picker(L("默认编码"), selection: $settings.defaultEncoding) {
                ForEach(TextEncoding.allCases, id: \.rawValue) { Text($0.displayName).tag($0.rawValue) }
            }
            Picker(L("默认换行符"), selection: $settings.defaultEnding) {
                ForEach(LineEnding.allCases, id: \.rawValue) { Text($0.displayName).tag($0.rawValue) }
            }
            Stepper(LF("最近文件数量 %ld", settings.recentLimit), value: $settings.recentLimit, in: 1...100)
            Stepper(LF("恢复快照间隔 %ld 秒", Int(settings.snapshotInterval)), value: $settings.snapshotInterval, in: 5...300, step: 5)
            Toggle(L("检查外部文件变化"), isOn: $settings.externalChanges)
            }
        }.padding(24) }.frame(width: 480, height: 650).onAppear { shortcuts = settings.shortcuts }
    }
}
