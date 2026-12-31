import AppKit

/// Keep document coordinates stable while AppKit tiles the ruler and text view.
final class EditorScrollView: NSScrollView {
    private var updatingDocumentGeometry = false
    private(set) var isUpdatingViewportGeometry = false
    var onViewportGeometrySettled: (() -> Void)?

    override func tile() {
        let nested = isUpdatingViewportGeometry
        let origin = contentView.bounds.origin
        isUpdatingViewportGeometry = true
        super.tile()
        reserveLineNumberGutter()
        fitDocumentToViewport()
        if !nested { restoreOrigin(origin) }
        isUpdatingViewportGeometry = nested
        if !nested { onViewportGeometrySettled?() }
    }

    override func layout() {
        let nested = isUpdatingViewportGeometry
        let origin = contentView.bounds.origin
        isUpdatingViewportGeometry = true
        super.layout()
        super.tile()
        reserveLineNumberGutter()
        fitDocumentToViewport()
        if !nested { restoreOrigin(origin) }
        isUpdatingViewportGeometry = nested
        if !nested { onViewportGeometrySettled?() }
    }

    private func restoreOrigin(_ origin: NSPoint) {
        contentView.scroll(to: NSPoint(x: max(0, origin.x), y: max(0, origin.y)))
        reflectScrolledClipView(contentView)
    }

    private func reserveLineNumberGutter() {
        guard hasVerticalRuler, rulersVisible, let ruler = verticalRulerView else { return }
        let current = contentView.frame
        let leading = max(current.minX, ruler.frame.maxX)
        let frame = NSRect(x: leading, y: current.minY,
                           width: max(0, current.maxX - leading), height: current.height)
        if contentView.frame != frame { contentView.frame = frame }
    }

    private func fitDocumentToViewport() {
        guard !updatingDocumentGeometry, let editor = documentView as? NSTextView else { return }
        let viewport = contentView.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        updatingDocumentGeometry = true
        defer { updatingDocumentGeometry = false }
        if editor.minSize != viewport { editor.minSize = viewport }
        var frame = editor.frame
        frame.origin = .zero
        frame.size.width = editor.isHorizontallyResizable ? max(frame.width, viewport.width) : viewport.width
        frame.size.height = max(frame.height, viewport.height)
        if frame != editor.frame { editor.frame = frame }
    }
}
