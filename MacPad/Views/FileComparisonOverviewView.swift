import AppKit
import SwiftUI

struct ComparisonOverviewMarker: Equatable {
    let hunk: Int
    let rowStart: Int
    let rowCount: Int
    let kind: ComparisonRowKind
}

enum ComparisonOverviewLayout {
    static func markers(result: FileComparisonResult, height: CGFloat) -> [ComparisonOverviewMarker] {
        guard !result.rows.isEmpty, height > 0 else { return [] }
        return result.hunks.enumerated().map { index, hunk in
            let kinds = result.rows[hunk.rows].map(\.kind)
            let kind = kinds.first(where: { $0 == .changed }) ?? kinds.first ?? .changed
            return ComparisonOverviewMarker(hunk: index, rowStart: hunk.rows.lowerBound,
                                            rowCount: max(1, hunk.rows.count), kind: kind)
        }
    }
}

struct ComparisonOverviewView: NSViewRepresentable {
    static let preferredWidth: CGFloat = 45
    @ObservedObject var model: FileComparisonModel

    func makeNSView(context: Context) -> ComparisonOverviewNSView {
        ComparisonOverviewNSView(model: model)
    }

    func updateNSView(_ view: ComparisonOverviewNSView, context: Context) {
        view.model = model
        view.needsDisplay = true
    }
}

@MainActor
final class ComparisonOverviewNSView: NSView {
    var model: FileComparisonModel { didSet { needsDisplay = true } }

    init(model: FileComparisonModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(L("差异概览"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let palette = model.settings.palette(for: .editor, fallback: effectiveAppearance)
        palette.background.setFill()
        bounds.fill()
        guard let result = model.result, !result.rows.isEmpty else { return }
        let markers = ComparisonOverviewLayout.markers(result: result, height: bounds.height)
        let rowHeight = bounds.height / CGFloat(result.rows.count)
        let markerWidth = max(4, bounds.width - 4)
        for marker in markers {
            let y = CGFloat(marker.rowStart) * rowHeight
            let height = max(3, CGFloat(marker.rowCount) * rowHeight)
            let color = color(for: marker.kind, palette: palette)
            color.setFill()
            NSRect(x: 2, y: y, width: markerWidth, height: min(height, bounds.height - y)).fill()
            if marker.hunk == model.selectedHunk {
                palette.foreground.withAlphaComponent(0.8).setStroke()
                let outline = NSRect(x: 1, y: max(0, y - 1), width: markerWidth + 2, height: min(height + 2, bounds.height - max(0, y - 1)))
                NSBezierPath(rect: outline).stroke()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let result = model.result, !result.rows.isEmpty else { return }
        let point = convert(event.locationInWindow, from: nil)
        let row = min(result.rows.count - 1, max(0, Int((point.y / max(1, bounds.height)) * CGFloat(result.rows.count))))
        model.navigate(to: row)
        needsDisplay = true
    }

    private func color(for kind: ComparisonRowKind, palette: RegionPalette) -> NSColor {
        let differencePalette = ComparisonDifferencePalette(background: palette.background,
                                                             foreground: palette.foreground,
                                                             custom: model.settings.comparisonDifferenceTheme)
        switch kind {
        case .added: return differencePalette.rowColor(for: .added, side: .right)
        case .deleted: return differencePalette.rowColor(for: .deleted, side: .left)
        case .changed: return differencePalette.rowColor(for: .changed, side: .right)
        case .equal: return palette.secondary
        }
    }
}
