import Foundation

enum WorkspaceAction: Int, CaseIterable {
    case newFile, newFolder, rename, trash, reveal, copyPath, refresh

    var title: String {
        switch self {
        case .newFile: return L("新建文件…")
        case .newFolder: return L("新建文件夹…")
        case .rename: return L("重命名…")
        case .trash: return L("移到废纸篓…")
        case .reveal: return L("在 Finder 中显示")
        case .copyPath: return L("复制路径")
        case .refresh: return L("刷新文件夹")
        }
    }
}
