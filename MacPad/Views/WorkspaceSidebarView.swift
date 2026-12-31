import SwiftUI
import AppKit

struct WorkspaceSidebarView: View {
    @ObservedObject var workspace: WorkspaceService
    @Environment(\.colorScheme) private var inheritedScheme
    var openFile: (URL) -> Void
    var manageFile: (WorkspaceAction, WorkspaceNode) -> Void = { _, _ in }
    var palette: RegionPalette? = nil

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(workspace.root?.url.lastPathComponent ?? L("文件夹")).font(.headline).lineLimit(1)
                    .help(workspace.root?.url.path ?? "")
                Spacer(minLength: 0)
                Button(action: workspace.refresh) { Image(systemName: "arrow.clockwise") }.help(L("刷新文件夹"))
                Button { workspace.sidebarVisible = false } label: { Image(systemName: "sidebar.left") }.help(L("隐藏侧栏"))
            }
            .buttonStyle(.borderless).padding(10)
            Divider()
            WorkspaceOutline(workspace: workspace, openFile: openFile, manageFile: manageFile, palette: palette)
                .accessibilityIdentifier("workspaceTree")
        }
        .foregroundColor(palette.map { Color(nsColor: $0.foreground) })
        .background(Color(nsColor: palette?.background ?? .windowBackgroundColor))
        .environment(\.colorScheme, palette?.colorScheme ?? inheritedScheme)
        .clipped()
    }
}

private struct WorkspaceOutline: NSViewRepresentable {
    @ObservedObject var workspace: WorkspaceService
    var openFile: (URL) -> Void
    var manageFile: (WorkspaceAction, WorkspaceNode) -> Void
    var palette: RegionPalette?

    func makeCoordinator() -> Coordinator { Coordinator(workspace: workspace, openFile: openFile, manageFile: manageFile) }
    func makeNSView(context: Context) -> NSScrollView {
        let outline = WorkspaceOutlineView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.rowHeight = 26
        outline.style = .sourceList
        outline.autoresizesOutlineColumn = true
        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.target = context.coordinator
        outline.action = #selector(Coordinator.activate(_:))
        outline.menu = NSMenu()
        outline.contextMenuProvider = { [weak coordinator = context.coordinator] node in
            coordinator?.contextMenu(for: node)
        }
        outline.setAccessibilityIdentifier("workspaceOutline")
        let scroll = NSScrollView()
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true
        scroll.contentView.wantsLayer = true
        scroll.contentView.layer?.masksToBounds = true
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        context.coordinator.outline = outline
        return scroll
    }
    func updateNSView(_ view: NSScrollView, context: Context) {
        context.coordinator.openFile = openFile
        context.coordinator.manageFile = manageFile
        context.coordinator.applyPalette(palette, to: view)
        context.coordinator.reload()
    }

    @MainActor final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        let workspace: WorkspaceService
        var openFile: (URL) -> Void
        var manageFile: (WorkspaceAction, WorkspaceNode) -> Void
        weak var outline: NSOutlineView?
        var restoring = false
        var revision = -1
        var palette: RegionPalette?
        init(workspace: WorkspaceService, openFile: @escaping (URL) -> Void,
             manageFile: @escaping (WorkspaceAction, WorkspaceNode) -> Void) {
            self.workspace = workspace
            self.openFile = openFile
            self.manageFile = manageFile
        }
        func applyPalette(_ palette: RegionPalette?, to scroll: NSScrollView) {
            guard self.palette?.paletteSignature != palette?.paletteSignature else { return }
            self.palette = palette
            scroll.appearance = palette?.appearance
            scroll.drawsBackground = true
            scroll.backgroundColor = palette?.background ?? .windowBackgroundColor
            scroll.contentView.drawsBackground = true
            scroll.contentView.backgroundColor = scroll.backgroundColor
            outline?.appearance = palette?.appearance
            outline?.backgroundColor = scroll.backgroundColor
            outline?.enumerateAvailableRowViews { row, index in
                (row as? WorkspaceRowView)?.palette = palette
                (self.outline?.view(atColumn: 0, row: index, makeIfNecessary: false) as? WorkspaceCellView)?.palette = palette
                row.needsDisplay = true
            }
        }
        func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
            let row = WorkspaceRowView()
            row.palette = palette
            return row
        }
        func contextMenu(for clickedNode: WorkspaceNode?) -> NSMenu? {
            guard let node = clickedNode ?? workspace.root else { return nil }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for action in WorkspaceAction.allCases {
                if action == .rename || action == .reveal || action == .refresh { menu.addItem(.separator()) }
                let item = NSMenuItem(title: action.title, action: #selector(manage(_:)), keyEquivalent: "")
                item.tag = action.rawValue
                item.target = self
                item.representedObject = node
                if action == .rename || action == .trash { item.isEnabled = node.url != workspace.root?.url }
                menu.addItem(item)
            }
            return menu
        }
        @objc func manage(_ sender: NSMenuItem) {
            guard let action = WorkspaceAction(rawValue: sender.tag), let node = sender.representedObject as? WorkspaceNode else { return }
            manageFile(action, node)
        }
        func reload() {
            guard let outline, revision != workspace.revision else { return }
            revision = workspace.revision
            restoring = true
            outline.reloadData()
            if let root = workspace.root { restoreExpansion(root) }
            restoring = false
        }
        func restoreExpansion(_ node: WorkspaceNode) {
            guard workspace.expandedPaths.contains(node.url.path) else { return }
            outline?.expandItem(node)
            node.children?.forEach { restoreExpansion($0) }
        }
        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            if item == nil { return workspace.root == nil ? 0 : 1 }
            return (item as? WorkspaceNode)?.children?.count ?? 0
        }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            if let node = item as? WorkspaceNode { return node.children![index] }
            return workspace.root!
        }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? WorkspaceNode)?.isExpandable ?? false
        }
        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? WorkspaceNode else { return nil }
            let cell = WorkspaceCellView()
            let icon = NSImageView()
            let label = NSTextField(labelWithString: node.url.lastPathComponent.isEmpty ? node.url.path : node.url.lastPathComponent)
            label.lineBreakMode = .byTruncatingMiddle
            if let error = node.error { label.stringValue += " — " + error; label.textColor = .systemRed }
            else if node.isLoading { label.stringValue += " — " + L("正在读取…") }
            let symbol = node.error != nil ? "exclamationmark.triangle" : node.isSymbolicLink ? "arrow.turn.up.right" : node.isDirectory ? "folder" : "doc"
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = node.isDirectory ? .controlAccentColor : .secondaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(icon)
            cell.addSubview(label)
            cell.imageView = icon
            cell.textField = label
            cell.isError = node.error != nil
            cell.palette = palette
            cell.toolTip = node.error.map { node.url.path + "\n" + $0 } ?? node.url.path
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
            return cell
        }
        func outlineViewItemDidExpand(_ notification: Notification) {
            guard !restoring, let node = notification.userInfo?["NSObject"] as? WorkspaceNode else { return }
            workspace.setExpanded(node, expanded: true)
        }
        func outlineViewItemDidCollapse(_ notification: Notification) {
            guard !restoring, let node = notification.userInfo?["NSObject"] as? WorkspaceNode else { return }
            workspace.setExpanded(node, expanded: false)
        }
        @objc func activate(_ sender: NSOutlineView) {
            guard let node = sender.item(atRow: sender.clickedRow) as? WorkspaceNode else { return }
            if node.error != nil { workspace.retry(node) }
            else if !node.isDirectory { openFile(node.url) }
        }
    }
}

private final class WorkspaceOutlineView: NSOutlineView {
    var contextMenuProvider: ((WorkspaceNode?) -> NSMenu?)?
    override var allowsVibrancy: Bool { false }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        let node = item(atRow: row) as? WorkspaceNode
        if row >= 0 { selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        return contextMenuProvider?(node)
    }
}

private final class WorkspaceCellView: NSTableCellView {
    var palette: RegionPalette? { didSet { updateTextColor() } }
    var isError = false
    override var backgroundStyle: NSView.BackgroundStyle { didSet { updateTextColor() } }

    private func updateTextColor() {
        if backgroundStyle == .emphasized {
            textField?.textColor = palette?.selectionForeground ?? .alternateSelectedControlTextColor
        } else {
            textField?.textColor = isError ? .systemRed : palette?.foreground ?? .labelColor
        }
    }
}

private final class WorkspaceRowView: NSTableRowView {
    var palette: RegionPalette?
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isSelected ? .emphasized : .normal }

    override func drawSelection(in dirtyRect: NSRect) {
        guard let palette else { super.drawSelection(in: dirtyRect); return }
        palette.selection.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 3, dy: 1), xRadius: 5, yRadius: 5).fill()
    }
}
