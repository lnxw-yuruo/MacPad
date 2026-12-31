import AppKit
import SwiftUI

@main struct TabBarSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        let state = AppState()
        let original = state.active!
        original.text = "existing draft"
        let host = NSHostingView(rootView: MainWindowView(state: state, settings: state.settings))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        func settle() {
            let end = Date().addingTimeInterval(0.25)
            while Date() < end {
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
        }
        func emptyAreas(_ view: NSView) -> [TabBarEmptyArea.EmptyView] {
            (view as? TabBarEmptyArea.EmptyView).map { [$0] } ?? view.subviews.flatMap(emptyAreas)
        }
        func click(_ target: NSView, count: Int) {
            let point = target.convert(NSPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: count, clickCount: count, pressure: 1)!
            target.mouseDown(with: event)
        }
        func hit(_ point: NSPoint) -> NSView? { host.hitTest(host.convert(point, to: host.superview)) }
        settle()
        let blank = emptyAreas(host).first!
        precondition(blank.bounds.width > 500 && blank.bounds.height == 34, "blank target fills only the remaining tab strip")
        let frame = blank.convert(blank.bounds, to: host)
        precondition(frame.minX > 80, "blank target begins after tabs and the plus button")
        precondition(hit(NSPoint(x: frame.midX, y: frame.midY)) === blank, "blank tab strip receives mouse clicks")
        precondition(hit(NSPoint(x: frame.minX - 10, y: frame.midY)) !== blank, "plus button is outside blank target")
        precondition(hit(NSPoint(x: frame.midX, y: frame.maxY + 10)) !== blank, "editor is outside blank target")
        click(blank, count: 1)
        precondition(state.documents.count == 1 && state.selectedID == original.id)
        click(blank, count: 2)
        settle()
        let created = state.active!
        precondition(state.documents.count == 2 && created.id != original.id && created.text.isEmpty && created.url == nil)
        precondition(created.title == "new 2" && original.text == "existing draft")
        precondition(window.firstResponder === state.surface(for: created).textView, "new tab receives editing focus")
        click(emptyAreas(host).first!, count: 3)
        precondition(state.documents.count == 2, "third click cannot create a second tab")
        for size in [NSSize(width: 480, height: 320), NSSize(width: 1600, height: 900)] {
            window.setContentSize(size)
            settle()
            let current = emptyAreas(host).first!
            precondition(current.bounds.width > 0 && current.bounds.height == 34)
            precondition(current.convert(current.bounds, to: host).maxX <= size.width + 1)
        }
        for document in state.documents { document.savedText = document.text; state.close(document) }
        settle()
        click(emptyAreas(host).first!, count: 2)
        settle()
        precondition(state.documents.count == 1 && state.active?.text.isEmpty == true, "empty workspace tab strip can create a document")
        for _ in 0..<30 { state.newDocument() }
        settle()
        precondition(emptyAreas(host).allSatisfy { $0.bounds.width == 0 || $0.visibleRect.isEmpty }, "overflowing tabs do not gain an overlapping blank hit target")
        precondition(state.prepareTermination())
        print("PASS blank tab strip double-click, single/triple click, focus, resizing, empty workspace and overflow boundaries")
    }
}
