import AppKit
import SwiftUI

struct FileComparisonView: View {
    @ObservedObject var model: FileComparisonModel
    @ObservedObject private var settings: EditorSettings

    init(model: FileComparisonModel) {
        self.model = model
        self.settings = model.settings
    }

    var body: some View {
        let palette = settings.palette(for: .editor, fallback: NSApp.effectiveAppearance)
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                sourceHeader(.left)
                Button(action: model.swapSides) { Image(systemName: "arrow.left.arrow.right") }
                    .help(L("交换两侧"))
                    .padding(.top, 4)
                sourceHeader(.right)
            }.padding(8)
            Divider()
            HStack(spacing: 10) {
                Button(action: model.previousDifference) { Image(systemName: "chevron.up") }.disabled(model.result?.hunks.isEmpty != false).help(L("上一个差异"))
                Button(action: model.nextDifference) { Image(systemName: "chevron.down") }.disabled(model.result?.hunks.isEmpty != false).help(L("下一个差异"))
                Text(LF("%ld 个差异", model.result?.hunks.count ?? 0)).font(.caption)
                Spacer(minLength: 0)
                if model.isComputing { ProgressView().controlSize(.small) }
                Button(action: model.formatBoth) { Image(systemName: "text.badge.checkmark") }
                    .disabled(!model.canMergeLeft && !model.canMergeRight).help(L("格式化两侧"))
                Button(action: model.refresh) { Image(systemName: "arrow.clockwise") }.help(L("重新比较"))
            }.padding(.horizontal, 10).padding(.vertical, 6)
            HStack(spacing: 0) {
                FileComparisonScrollView(model: model)
                Divider()
                ComparisonOverviewView(model: model)
                    .frame(width: ComparisonOverviewView.preferredWidth)
                    .accessibilityIdentifier("comparison.overview")
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text(model.status)
                Text(L("可直接编辑两侧文本，修改同步至原标签。"))
            }.font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
        .background(Color(palette.background))
        .environment(\.colorScheme, palette.appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
        .environment(\.locale, Locale(identifier: interfaceLanguageIdentifier(settings.interfaceLanguage)))
    }

    private func sourceTitle(_ document: EditorDocument) -> String {
        guard model.documents.filter({ $0.title == document.title }).count > 1,
              let parent = document.url?.deletingLastPathComponent().path else { return document.title }
        return document.title + " — " + parent
    }

    private func sourceHeader(_ side: FileComparisonSide) -> some View {
        let document = side == .left ? model.leftDocument : model.rightDocument
        let caption = document.map { $0.url?.path ?? L("未保存文档") } ?? L("尚未选择文件")
        return VStack(alignment: .leading, spacing: 6) {
            Text(side == .left ? L("左侧文件") : L("右侧文件")).font(.caption).foregroundStyle(.secondary)
            Picker("", selection: side == .left ? $model.leftID : $model.rightID) {
                Text(L("选择已打开标签")).tag(Optional<UUID>.none)
                ForEach(model.documents) { document in
                    Text(sourceTitle(document) + (document.isDirty ? " •" : "")).tag(Optional(document.id))
                }
            }.labelsHidden().frame(maxWidth: .infinity)
            Text(caption)
                .font(.caption2).lineLimit(1).truncationMode(.middle)
                .help(caption)
            HStack(spacing: 8) {
                Button { model.chooseFile(side) } label: { Label(L("从电脑选择…"), systemImage: "folder") }
                    .help(L("从电脑选择要对比的文本文件"))
                    .accessibilityIdentifier("comparison.\(side == .left ? "left" : "right").chooseFile")
                Button { model.undo(side) } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(side == .left ? !model.canUndoLeft : !model.canUndoRight).help(L("撤销"))
                Button { model.format(side) } label: { Image(systemName: "text.alignleft") }
                    .disabled(!((side == .left ? model.leftDocument : model.rightDocument).map { $0.canEdit() && !$0.isLargeFile } ?? false)).help(L("格式化"))
                Button { Task { await model.save(side) } } label: { Image(systemName: "square.and.arrow.down") }
                    .disabled(!((side == .left ? model.leftDocument : model.rightDocument).map { $0.canEdit() && !$0.isLargeFile } ?? false)).help(L("保存"))
                Spacer(minLength: 0)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
