import AppKit
import SwiftUI

@main struct OpenOriginSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        setbuf(stdout, nil)
        let base = MacPadEnvironment.testRoot!
        let state = AppState()
        var host = NSHostingView(rootView: MainWindowView(state: state, settings: state.settings))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        func settle() async throws {
            for _ in 0..<40 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        func check(_ document: EditorDocument, y: CGFloat = 0) {
            let surface = state.surface(for: document)
            let origin = surface.scrollView.contentView.bounds.origin
            print("viewport \(document.title) \(origin), saved \(document.scrollY), frame \(surface.textView.frame)")
            precondition(abs(origin.y - y) < 1 && abs(origin.x) < 1, "opening must preserve requested origin")
            let glyph = surface.textView.layoutManager!.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: surface.textView.textContainer!)
            let first = glyph.offsetBy(dx: surface.textView.textContainerOrigin.x, dy: surface.textView.textContainerOrigin.y)
            if y == 0 { precondition(surface.textView.visibleRect.intersects(first), "first glyph must remain visible") }
            let textOrigin = surface.scrollView.convert(surface.textView.textContainerOrigin, from: surface.textView)
            let gutter = surface.ruler.convert(surface.ruler.bounds, to: surface.scrollView)
            precondition(textOrigin.x >= gutter.maxX, "gutter must reserve first glyph space")
        }
        try await settle()
        for (name, text) in [
            ("large.json", "[\n" + (1...5000).map { "{\"line\": \($0), \"body\": \"value\"}" }.joined(separator: ",\n") + "\n]"),
            ("short.txt", "first line\nsecond line\n"),
            ("long.txt", String(repeating: "first line ", count: 500) + "\nlast line")
        ] {
            if name == "long.txt" { state.settings.wrap = false }
            let file = base.appendingPathComponent(name)
            try Data(text.utf8).write(to: file)
            state.open(file)
            for _ in 0..<200 {
                if state.active?.url == file.standardizedFileURL.resolvingSymlinksInPath() { break }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            try await settle()
            precondition(state.active?.url == file.standardizedFileURL.resolvingSymlinksInPath())
            check(state.active!)
            window.setContentSize(NSSize(width: 700, height: 450))
            try await settle()
            check(state.active!)
            window.setContentSize(NSSize(width: 1100, height: 750))
            try await settle()
            check(state.active!)
        }
        let horizontal = state.surface(for: state.active!)
        horizontal.scrollView.contentView.scroll(to: NSPoint(x: 500, y: 0))
        horizontal.scrollView.reflectScrolledClipView(horizontal.scrollView.contentView)
        window.setContentSize(NSSize(width: 700, height: 450))
        try await settle()
        precondition(horizontal.scrollView.contentView.bounds.minX == 500, "resizing keeps intentional horizontal scrolling")
        window.setContentSize(NSSize(width: 1100, height: 750))
        try await settle()
        precondition(horizontal.scrollView.contentView.bounds.minX == 500, "later layouts cannot reset user scrolling")
        let horizontalDocument = state.active!
        let large = state.documents.first { $0.url?.lastPathComponent == "large.json" }!
        state.selectedID = large.id
        try await settle()
        check(large)
        let surface = state.surface(for: large)
        surface.scrollView.contentView.scroll(to: NSPoint(x: 0, y: 1234))
        surface.scrollView.reflectScrolledClipView(surface.scrollView.contentView)
        try await settle()
        check(large, y: 1234)
        state.selectedID = state.documents.last!.id
        try await settle()
        state.selectedID = large.id
        try await settle()
        check(large, y: 1234)
        state.selectedID = horizontalDocument.id
        try await settle()
        precondition(abs(horizontal.scrollView.contentView.bounds.minX - 500) < 1, "tab reattachment restores horizontal position")
        precondition(state.prepareTermination())
        let recoveryDirectory = base.appendingPathComponent("recovery")
        do {
            let seed = try SessionJournal.recover(directory: recoveryDirectory)
            try seed.replaceSession(SessionSnapshot(documents: state.documents.map { $0.snapshot() }, selectedID: large.id))
        }
        let recovered = AppState(sessionDirectory: recoveryDirectory)
        let recoveredLarge = recovered.documents.first { $0.url?.lastPathComponent == "large.json" }!
        precondition(recoveredLarge.scrollY == 1234, "session stores the user viewport")
        let recoveredHorizontal = recovered.documents.first { $0.id == horizontalDocument.id }!
        precondition(recoveredHorizontal.scrollX == 500, "session stores horizontal position")
        recovered.selectedID = recoveredHorizontal.id
        host = NSHostingView(rootView: MainWindowView(state: recovered, settings: recovered.settings))
        window.contentView = host
        try await settle()
        precondition(abs(recovered.surface(for: recoveredHorizontal).scrollView.contentView.bounds.minX - 500) < 1, "new native surface restores horizontal session position")
        recovered.selectedID = recoveredLarge.id
        host = NSHostingView(rootView: MainWindowView(state: recovered, settings: recovered.settings))
        window.contentView = host
        try await settle()
        let recoveredSurface = recovered.surface(for: recoveredLarge)
        precondition(abs(recoveredSurface.scrollView.contentView.bounds.minY - 1234) < 1,
                     "new native surface restores the saved session viewport")
        window.setContentSize(NSSize(width: 700, height: 450))
        try await settle()
        precondition(abs(recoveredSurface.scrollView.contentView.bounds.minY - 1234) < 1,
                     "resizing keeps the restored viewport")
        precondition(recovered.prepareTermination())
        print("PASS asynchronous opens, first-line visibility, resizing, user scrolling and session viewport")
    }
}
