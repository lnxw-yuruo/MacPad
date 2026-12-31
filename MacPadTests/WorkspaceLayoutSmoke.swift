import AppKit
import SwiftUI

@main struct WorkspaceLayoutSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let base = MacPadEnvironment.testRoot!
        let folder = base.appendingPathComponent("files")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("text".utf8).write(to: folder.appendingPathComponent("sub/file.txt"))
        let state = AppState()
        state.workspace.open(folder)
        await state.workspace.waitForLoads()
        let host = NSHostingView(rootView: MainWindowView(state: state, settings: state.settings))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        func settle() {
            let deadline = Date().addingTimeInterval(0.2)
            while Date() < deadline {
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
        }
        func outlines(_ view: NSView) -> [NSOutlineView] {
            (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap { outlines($0) }
        }
        settle()
        let outline = outlines(host).first!
        precondition(outline.menu != nil, "file tree exposes a native management context menu")
        precondition(outline.numberOfRows == 2, "native outline shows the root and immediate child")
        let node = state.workspace.root!.children![0]
        func contextMenu(row: Int) -> NSMenu {
            let bounds = row >= 0 ? outline.rect(ofRow: row) : NSRect(x: 0, y: outline.rect(ofRow: outline.numberOfRows - 1).maxY + 10, width: outline.bounds.width, height: 1)
            let point = outline.convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            return outline.menu(for: event)!
        }
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let childMenu = contextMenu(row: 1)
        let childActions = childMenu.items.filter { !$0.isSeparatorItem }
        precondition(childActions.map(\.tag) == WorkspaceAction.allCases.map(\.rawValue), "all management actions are available")
        precondition(childActions.allSatisfy { ($0.representedObject as? WorkspaceNode) === node }, "context menu targets the clicked node instead of the previous selection")
        precondition(childActions.first { $0.tag == WorkspaceAction.rename.rawValue }!.isEnabled)
        let rootActions = contextMenu(row: 0).items.filter { !$0.isSeparatorItem }
        precondition(rootActions.filter { $0.tag == WorkspaceAction.rename.rawValue || $0.tag == WorkspaceAction.trash.rawValue }.allSatisfy { !$0.isEnabled }, "root destructive actions are disabled")
        let blankActions = contextMenu(row: -1).items.filter { !$0.isSeparatorItem }
        precondition(blankActions.allSatisfy { ($0.representedObject as? WorkspaceNode) === state.workspace.root }, "blank area targets the root")
        precondition(node.children == nil)
        outline.expandItem(node)
        await state.workspace.waitForLoads()
        settle()
        precondition(node.children?.count == 1 && outline.numberOfRows == 3, "native disclosure lazily reads children")
        outline.collapseItem(node)
        precondition(!state.workspace.expandedPaths.contains(node.url.path))
        for index in 0..<80 { try Data().write(to: folder.appendingPathComponent(String(format: "row-%03d.txt", index))) }
        state.workspace.refresh()
        await state.workspace.waitForLoads()
        settle()
        let treeScroll = outline.enclosingScrollView!
        treeScroll.contentView.scroll(to: NSPoint(x: 0, y: 39.5))
        treeScroll.reflectScrolledClipView(treeScroll.contentView)
        precondition(treeScroll.contentView.bounds.minY > 0, "fixture must scroll a partially visible directory row")
        precondition(treeScroll.layer?.masksToBounds == true, "native tree scroll view must clip rows below the sidebar header")
        precondition(treeScroll.contentView.layer?.masksToBounds == true, "native tree content clip must hold during partial-row scrolling")
        for size in [NSSize(width: 1100, height: 750), NSSize(width: 1800, height: 1000), NSSize(width: 700, height: 450), NSSize(width: 480, height: 320)] {
            window.setContentSize(size)
            settle()
            let editor = state.surface(for: state.active!).scrollView
            let editorFrame = editor.convert(editor.bounds, to: host)
            let treeFrame = outline.convert(outline.bounds, to: host)
            precondition(editorFrame.width >= 230 && editorFrame.height >= size.height - 160)
            precondition(editorFrame.minX >= treeFrame.maxX - 2, "sidebar and editor cannot overlap")
            precondition(editorFrame.maxX <= size.width + 2, "editor stays within the window")
            print("Workspace layout \(Int(size.width))x\(Int(size.height)) tree \(treeFrame) editor \(editorFrame)")
        }
        state.workspace.sidebarVisible = false
        settle()
        let editor = state.surface(for: state.active!).scrollView
        precondition(editor.convert(editor.bounds, to: host).width >= 456, "hiding sidebar returns width to editor")
        precondition(state.prepareTermination())
        print("PASS native workspace disclosure, collapse, narrow/fullscreen layouts sidebar hiding and partial-row clipping")
    }
}
