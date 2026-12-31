import SwiftUI
import AppKit

extension AppearanceRegion {
    var title: String {
        switch self {
        case .sidebar: return L("侧栏")
        case .chrome: return L("工具栏、标签与状态栏")
        case .editor: return L("编辑区")
        }
    }
}

extension RegionPalette {
    var colorScheme: ColorScheme {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }
}

struct RegionColorSettingsView: View {
    @ObservedObject var settings: EditorSettings

    var body: some View {
        GroupBox(L("分区配色")) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Menu(L("配色预设")) {
                        Button(L("跟随默认外观")) { settings.applyThemePreset(.defaults) }
                        Button(L("白色侧栏与深色编辑区")) { settings.applyThemePreset(.mixed) }
                        Button(L("浅青绿色")) { settings.applyThemePreset(.mint) }
                    }
                    Spacer()
                    Button(L("恢复默认")) { settings.applyThemePreset(.defaults) }
                }
                ForEach(AppearanceRegion.allCases, id: \.self) { region in
                    RegionColorRow(settings: settings, region: region)
                    if region != .editor { Divider() }
                }
                Text(L("分区配色优先于默认外观。自定义背景时，文字和控件随背景明暗适配。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(6)
        }
    }
}

struct ComparisonDifferenceColorSettingsView: View {
    @ObservedObject var settings: EditorSettings

    var body: some View {
        GroupBox(L("对比差异色")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("对比窗口的行背景、行内高亮和右侧变更概览使用这些颜色。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L("恢复默认")) { settings.comparisonDifferenceTheme = ComparisonDifferenceTheme() }
                }
                DifferenceColorRow(settings: settings, role: .removedRow)
                DifferenceColorRow(settings: settings, role: .insertedRow)
                DifferenceColorRow(settings: settings, role: .removedInline)
                DifferenceColorRow(settings: settings, role: .insertedInline)
            }
            .padding(6)
        }
    }
}

private struct DifferenceColorRow: View {
    @ObservedObject var settings: EditorSettings
    let role: ComparisonDifferenceColorRole
    @State private var hex = ""
    @State private var error = ""

    private var editorPalette: RegionPalette {
        settings.palette(for: .editor, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
    }

    private var selectedColor: NSColor {
        settings.comparisonDifferenceTheme.hex(for: role).flatMap(RegionPalette.color(hex:))
            ?? ComparisonDifferencePalette.defaultAccent(for: role, background: editorPalette.background)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(role.title).frame(width: 120, alignment: .leading)
            ColorPicker(role.title, selection: Binding(
                get: { Color(nsColor: selectedColor) },
                set: { color in
                    var theme = settings.comparisonDifferenceTheme
                    theme.setHex(RegionPalette.hex(NSColor(color)), for: role)
                    settings.comparisonDifferenceTheme = theme
                }
            ), supportsOpacity: false)
            .labelsHidden()
            .accessibilityIdentifier("comparison-color.\(role.rawValue).picker")
            TextField("#RRGGBB", text: Binding(get: { hex }, set: updateHex))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .frame(width: 110)
                .accessibilityLabel(role.title + " HEX")
                .accessibilityIdentifier("comparison-color.\(role.rawValue).hex")
            Spacer(minLength: 0)
        }
        .onAppear { synchronizeHex() }
        .onChange(of: settings.comparisonDifferenceTheme) { _ in synchronizeHex() }
        .onChange(of: settings.appearance) { _ in synchronizeHex() }
        .onChange(of: settings.theme) { _ in synchronizeHex() }
        if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
    }

    private func synchronizeHex() {
        hex = RegionPalette.hex(selectedColor)
        error = ""
    }

    private func updateHex(_ value: String) {
        guard value != hex else { return }
        hex = value
        guard let color = RegionPalette.color(hex: value) else {
            error = L("请输入 6 位 HEX 颜色，例如 #D73A49。")
            return
        }
        error = ""
        var theme = settings.comparisonDifferenceTheme
        theme.setHex(RegionPalette.hex(color), for: role)
        settings.comparisonDifferenceTheme = theme
    }
}

private extension ComparisonDifferenceColorRole {
    var title: String {
        switch self {
        case .removedRow: return L("左侧删除/修改行")
        case .insertedRow: return L("右侧新增/修改行")
        case .removedInline: return L("左侧行内差异")
        case .insertedInline: return L("右侧行内差异")
        }
    }
}

private struct RegionColorRow: View {
    @ObservedObject var settings: EditorSettings
    let region: AppearanceRegion
    @State private var hex = ""
    @State private var error = ""

    private var palette: RegionPalette {
        settings.palette(for: region, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
    }

    private var mode: Binding<String> {
        Binding(get: {
            settings.theme[region].backgroundHex == nil ? settings.theme[region].mode : "custom"
        }, set: { value in
            var theme = settings.theme[region]
            if value == "custom" {
                theme.backgroundHex = RegionPalette.hex(palette.background)
            } else {
                theme.mode = value
                theme.backgroundHex = nil
            }
            settings.theme[region] = theme
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(region.title)
                Spacer(minLength: 8)
                Picker(L("区域外观"), selection: mode) {
                    Text(L("跟随默认外观")).tag("inherit")
                    Text(L("浅色")).tag("light")
                    Text(L("深色")).tag("dark")
                    Text(L("自定义")).tag("custom")
                }
                .labelsHidden().frame(width: 145)
                .accessibilityIdentifier("theme.\(region.rawValue).mode")
            }
            HStack(spacing: 10) {
                Text(L("背景色")).foregroundStyle(.secondary)
                ColorPicker(region.title + " " + L("背景色"), selection: Binding(
                    get: { Color(nsColor: palette.background) },
                    set: { color in
                        let hex = RegionPalette.hex(NSColor(color))
                        guard settings.theme[region].backgroundHex != hex else { return }
                        settings.theme[region].backgroundHex = hex
                    }
                ), supportsOpacity: false)
                .labelsHidden()
                .accessibilityIdentifier("theme.\(region.rawValue).color")
                TextField("#RRGGBB", text: Binding(get: { hex }, set: updateHex))
                    .labelsHidden()
                    .accessibilityLabel(region.title + " HEX")
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 110)
                    .accessibilityIdentifier("theme.\(region.rawValue).hex")
                Spacer(minLength: 0)
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onAppear { synchronizeHex() }
        .onChange(of: settings.theme) { _ in synchronizeHex() }
        .onChange(of: settings.appearance) { _ in synchronizeHex() }
    }

    private func synchronizeHex() {
        hex = RegionPalette.hex(palette.background)
        error = ""
    }

    private func updateHex(_ value: String) {
        guard value != hex else { return }
        hex = value
        guard let color = RegionPalette.color(hex: value) else {
            error = L("请输入 6 位 HEX 颜色，例如 #DDF4EE。")
            return
        }
        error = ""
        settings.theme[region].backgroundHex = RegionPalette.hex(color)
    }
}
