import AppKit
import SwiftUI

@main struct LayoutSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        let state = AppState()
        state.settings.appearance = "dark"
        let document = state.active!
        state.newDocument()
        state.selectedID = document.id
        document.language = "JSON"
        document.text = (1...300).map { "line \($0) · 中文 · {\"value\": \($0)}" }.joined(separator: "\n")
        for visible in [NSRect(x: 0, y: 0, width: 640, height: 440), NSRect(x: -1440, y: 100, width: 1440, height: 850), NSRect(x: 0, y: 0, width: 3840, height: 2060)] {
            let size = WindowGeometry.initialContentSize(in: visible)
            precondition(size.width < visible.width && size.height < visible.height, "initial window must fit actual screen")
            let fitted = WindowGeometry.fittedFrame(NSRect(x: -5000, y: 5000, width: 4000, height: 3000), in: visible)
            precondition(visible.contains(fitted), "saved window must fit another screen")
        }
        let host = NSHostingView(rootView: MainWindowView(state: state, settings: state.settings))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        for size in [NSSize(width: 1100, height: 750), NSSize(width: 1800, height: 1000), NSSize(width: 700, height: 450), NSSize(width: 480, height: 320)] {
            window.setContentSize(size)
            let deadline = Date().addingTimeInterval(0.3)
            while Date() < deadline {
                host.layoutSubtreeIfNeeded()
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
            let editor = state.surface(for: state.active!).scrollView
            editor.contentView.scroll(to: NSPoint(x: 0, y: 315.5))
            editor.reflectScrolledClipView(editor.contentView)
            let frame = editor.convert(editor.bounds, to: host)
            print("Layout \(Int(size.width))x\(Int(size.height)) editor \(frame)")
            precondition(frame.height >= size.height - 160, "editor must fill remaining window height")
            precondition(frame.width >= size.width - 24, "editor must fill window width")
            precondition(frame.minY < 140, "tabs and toolbar must remain at top")
            precondition(editor.superview?.layer?.masksToBounds == true, "native editor host must clip all content")
            precondition(editor.contentView.layer?.masksToBounds == true, "document clip must hold during partial-line scrolling")
            precondition(state.surface(for: document).ruler.layer?.masksToBounds == true, "ruler must not paint over tabs")
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
                if let data = bitmap.representation(using: .png, properties: [:]) {
                    let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/layout-\(Int(size.width)).png")
                    try! data.write(to: path)
                }
            }
        }
        state.newDocument()
        let short = state.active!
        short.text = "package example;\nclass Demo {}\n"
        host.layoutSubtreeIfNeeded()
        let shortDeadline = Date().addingTimeInterval(0.5)
        while Date() < shortDeadline { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
        let surface = state.surface(for: short)
        let viewport = surface.scrollView.contentView.bounds.size
        precondition(surface.textView.frame.height >= viewport.height, "short document must fill viewport height")
        precondition(surface.textView.frame.width >= viewport.width, "short document must fill viewport width")
        precondition(surface.textView.frame.origin == .zero, "short document starts at native document origin")
        precondition(surface.scrollView.contentView.bounds.origin == .zero, "first short-document line must be visible at top-left")
        func checkGutter() {
            let origin = surface.scrollView.convert(surface.textView.textContainerOrigin, from: surface.textView)
            let rulerRect = surface.ruler.convert(surface.ruler.bounds, to: surface.scrollView)
            precondition(origin.x >= rulerRect.maxX, "line number gutter must reserve space before the first text glyph")
        }
        checkGutter()
        for size in [NSSize(width: 1800, height: 1000), NSSize(width: 700, height: 450)] {
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            precondition(surface.textView.frame.height >= surface.scrollView.contentView.bounds.height)
            checkGutter()
        }
        state.settings.lineNumbers = false
        surface.apply(state.settings)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        precondition(surface.scrollView.contentView.frame.minX == 0, "hiding line numbers returns gutter space")
        state.settings.lineNumbers = true
        surface.apply(state.settings)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        checkGutter()
        verifySelectionAutoscroll(surface, in: window, host: host)
        precondition(state.prepareTermination())
        print("PASS normal, large/fullscreen-sized and minimum window layouts")
    }

    @MainActor private static func verifySelectionAutoscroll(_ surface: EditorSurface, in window: NSWindow, host: NSView) {
        let scroll = surface.scrollView
        let editor = surface.textView
        let clip = scroll.contentView
        let original = "package example;\nclass Demo {}\n" + String(repeating: "long line ", count: 250)
        precondition(surface.replace(NSRange(location: 0, length: editor.string.utf16.count), with: original))
        for style in [NSScroller.Style.overlay, .legacy] {
            scroll.scrollerStyle = style
            for wrap in [true, false] {
                surface.settings.wrap = wrap
                surface.apply(surface.settings)
                host.layoutSubtreeIfNeeded()
                scroll.tile()
                clip.scroll(to: .zero)
                let baseline = editor.convert(editor.textContainerOrigin, to: host).x
                let partialSelection = NSRange(location: 3, length: 5)
                editor.setSelectedRange(partialSelection, affinity: .downstream, stillSelecting: true)
                let location = editor.convert(NSPoint(x: -12, y: editor.textContainerOrigin.y + 5), to: nil)
                let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: location, modifierFlags: [],
                                              timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                              eventNumber: 0, clickCount: 1, pressure: 1)!
                for _ in 0..<8 { _ = editor.autoscroll(with: drag) }
                let current = editor.convert(editor.textContainerOrigin, to: host).x
                precondition(clip.bounds.minX == 0 && abs(current - baseline) < 1,
                             "partial selection autoscroll shifted text by \(current - baseline) points")
                precondition(editor.string == original && editor.selectedRange() == partialSelection)
                editor.setSelectedRange(partialSelection, affinity: .downstream, stillSelecting: false)
                if !wrap {
                    let manager = editor.layoutManager!
                    manager.ensureLayout(for: editor.textContainer!)
                    editor.sizeToFit()
                    scroll.tile()
                    precondition(clip.documentRect.width > clip.bounds.width)
                    clip.scroll(to: NSPoint(x: 60, y: 0))
                    precondition(clip.bounds.minX >= 59, "unwrapped long lines must still scroll horizontally")
                }
            }
        }
        print("PASS partial selection at left edge keeps the editor aligned in both scroller styles and wrap modes")
    }
}
