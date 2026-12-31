import Foundation

/// Identity remains stable while a directory is loaded or expanded.
final class WorkspaceNode: NSObject {
    let url: URL
    let isDirectory: Bool
    let isSymbolicLink: Bool
    var children: [WorkspaceNode]?
    var isLoading = false
    var error: String?
    var isExpandable: Bool { isDirectory && !isSymbolicLink }

    init(url: URL, isDirectory: Bool, isSymbolicLink: Bool = false) {
        self.url = url
        self.isDirectory = isDirectory
        self.isSymbolicLink = isSymbolicLink
    }
}
