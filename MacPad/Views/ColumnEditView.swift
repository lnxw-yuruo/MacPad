import SwiftUI

struct ColumnEditView: View {
    @ObservedObject var document: EditorDocument
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var firstLine = 1
    @State private var lastLine = 1
    @State private var startColumn = 1
    @State private var endColumn = 1
    @State private var value = ""
    @State private var numbers = false
    @State private var firstNumber = 1
    var body: some View {
        Form {
            Text(L("列编辑")).font(.headline)
            Stepper(LF("起始行 %ld", firstLine), value: $firstLine, in: 1...1_000_000)
            Stepper(LF("结束行 %ld", lastLine), value: $lastLine, in: 1...1_000_000)
            Stepper(LF("起始列 %ld", startColumn), value: $startColumn, in: 1...100_000)
            Stepper(LF("结束列（不含）%ld", endColumn), value: $endColumn, in: 1...100_000)
            TextField(L("替换或插入内容"), text: $value)
            Toggle(L("插入连续数字"), isOn: $numbers)
            if numbers { Stepper(LF("起始数字 %ld", firstNumber), value: $firstNumber) }
            Text(L("行列从 1 开始。起始列等于结束列时插入。Tab 按设置展开，中文和 Emoji 按双列处理，短行补空格。")).font(.caption).foregroundStyle(.secondary)
            HStack { Button(L("取消")) { dismiss() }; Spacer(); Button(L("应用")) { apply(); dismiss() }.disabled(lastLine < firstLine || endColumn < startColumn).keyboardShortcut(.defaultAction) }
        }.padding(24).frame(width: 460)
    }
    func apply() {
        guard state.requireEditingPermission() else { return }
        var result = document.text
        if numbers {
            let count = LineEnding.lf.normalize(result).components(separatedBy: "\n").count
            guard firstLine <= count else { return }
            for line in (firstLine - 1)...min(lastLine - 1, count - 1) {
                result = TextTools.rectangle(in: result, lines: line...line, columns: (startColumn - 1)..<(endColumn - 1), replacement: "\(firstNumber + line - firstLine + 1)", tabWidth: state.settings.tabWidth)
            }
        } else {
            result = TextTools.rectangle(in: result, lines: (firstLine - 1)...(lastLine - 1), columns: (startColumn - 1)..<(endColumn - 1), replacement: value, tabWidth: state.settings.tabWidth)
        }
        state.surface(for: document).replace(NSRange(location: 0, length: (document.text as NSString).length), with: result)
    }
}
