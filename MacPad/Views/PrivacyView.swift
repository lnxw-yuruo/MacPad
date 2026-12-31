import SwiftUI
import AppKit

struct PrivacyView: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var confirmCleanup = false
    @State private var feedback = ""
    @State private var importPreferences = false
    @State private var importing = false

    private var policyURL: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "MacPadPrivacyPolicyURL") as? String,
              let url = URL(string: text), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L("隐私与恢复数据")).font(.title2.bold())
                Spacer()
                Button(L("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(L("文档内容、草稿、最近文件、文件访问授权和偏好设置保存在本机。MacPad 当前没有文档上传、广告或第三方统计服务。"))
            Text(L("会话会保存未手动保存的草稿及位置，供下次恢复。关闭标签后会更新当前会话；恢复快照和历史诊断副本可能保留旧内容，直到覆盖或主动清理。"))
            if DistributionChannel.usesDirectDistribution {
                Text(L("检查和下载更新时会向更新源请求版本与安装包信息。更新功能不会发送文档内容、文件路径或个人数据；可在设置中关闭自动检查更新。"))
            }
            Text(L("恢复文件使用本机文件访问权限保护，并校验完整性。请按内容敏感程度管理本机账户和磁盘保护。"))
                .foregroundStyle(.secondary)
            HStack {
                Button(L("在 Finder 中显示恢复数据")) {
                    NSWorkspace.shared.activateFileViewerSelecting([state.recoveryDirectory])
                }
                Button(L("导出草稿…")) { Task { _ = await state.exportSessionForExitAsync() } }
            }
            Button(L("清理历史诊断副本…")) { confirmCleanup = true }
            Divider()
            Toggle(L("同时导入旧版偏好设置"), isOn: $importPreferences).disabled(importing)
            Button(L("导入旧版会话…")) {
                importing = true
                Task {
                    do { if let result = try await state.chooseSessionBackup(importPreferences: importPreferences) { feedback = result } }
                    catch { feedback = error.localizedDescription }
                    importing = false
                }
            }.disabled(importing)
            if importing { ProgressView().controlSize(.small) }
            if let policyURL { Link(L("查看公开隐私政策"), destination: policyURL) }
            if !feedback.isEmpty { Text(feedback).font(.callout).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 540)
        .alert(L("清理历史诊断副本？"), isPresented: $confirmCleanup) {
            Button(L("取消"), role: .cancel) {}
            Button(L("清理"), role: .destructive) {
                Task {
                    do { feedback = LF("已清理 %ld 个历史诊断副本。", try await state.clearArchivedRecoveryAsync()) }
                    catch { feedback = error.localizedDescription }
                }
            }
        } message: {
            Text(L("将先保存当前会话，再删除已归档的损坏日志。当前草稿、活动日志和双份恢复快照会继续保留。"))
        }
    }
}
