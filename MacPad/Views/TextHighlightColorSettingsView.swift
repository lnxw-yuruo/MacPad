import SwiftUI
import AppKit

struct TextHighlightColorSettingsView: View {
    @ObservedObject var settings: EditorSettings

    var body: some View {
        GroupBox(L("文字高亮颜色")) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("分别设置选中文字与相同内容的底色。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(L("恢复默认")) { settings.textHighlightTheme = TextHighlightTheme() }
                }
                ForEach(TextHighlightColorRole.allCases, id: \.self) { role in
                    TextHighlightColorRow(settings: settings, role: role)
                }
            }.padding(6)
        }
    }
}

private struct TextHighlightColorRow: View {
    @ObservedObject var settings: EditorSettings
    let role: TextHighlightColorRole
    @State private var hex = ""
    @State private var error = ""

    private var title: String { role == .selection ? L("选中文字底色") : L("相同内容高亮底色") }
    private var palette: RegionPalette {
        settings.palette(for: .editor, fallback: NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)!)
    }
    private var color: NSColor { role == .selection ? palette.selection : palette.matchingBackground }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Button(L("恢复默认")) {
                    var theme = settings.textHighlightTheme
                    theme.setHex(nil, for: role)
                    if theme != settings.textHighlightTheme { settings.textHighlightTheme = theme }
                }
                .accessibilityIdentifier("highlight.\(role.rawValue).reset")
            }
            HStack(spacing: 8) {
                ColorPicker(title, selection: Binding(
                    get: { Color(nsColor: color) },
                    set: { save(RegionPalette.hex(NSColor($0))) }
                ), supportsOpacity: false)
                .labelsHidden()
                .accessibilityIdentifier("highlight.\(role.rawValue).picker")
                TextField("#RRGGBB", text: Binding(get: { hex }, set: updateHex))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 100)
                    .accessibilityLabel(title + " HEX")
                    .accessibilityIdentifier("highlight.\(role.rawValue).hex")
                Text(L("预览"))
                    .foregroundColor(Color(nsColor: role == .selection ? palette.selectionForeground : palette.foreground))
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background(Color(nsColor: color))
                Spacer(minLength: 0)
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .onAppear(perform: synchronize)
        .onChange(of: settings.textHighlightTheme) { _ in synchronize() }
        .onChange(of: settings.theme) { _ in synchronize() }
        .onChange(of: settings.appearance) { _ in synchronize() }
        // A system appearance transition publishes without changing saved settings.
        .onChange(of: RegionPalette.hex(color)) { _ in synchronize() }
    }

    private func synchronize() { hex = RegionPalette.hex(color); error = "" }

    private func updateHex(_ value: String) {
        guard value != hex else { return }
        hex = value
        guard let color = RegionPalette.color(hex: value) else {
            error = L("请输入 6 位 HEX 颜色，例如 #DDF4EE。")
            return
        }
        error = ""
        save(RegionPalette.hex(color))
    }

    private func save(_ value: String) {
        var theme = settings.textHighlightTheme
        theme.setHex(value, for: role)
        guard theme != settings.textHighlightTheme else { return }
        settings.textHighlightTheme = theme
    }
}
