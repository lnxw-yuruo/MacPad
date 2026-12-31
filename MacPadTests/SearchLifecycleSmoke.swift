import AppKit

actor SearchDeliveryGate {
    var entered = false
    var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func hold() async {
        entered = true
        if released { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        released = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }
}

@main struct SearchLifecycleSmoke {
    @MainActor static func wait(_ label: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<1000 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        fatalError("Timed out: \(label)")
    }
    @MainActor static func main() async throws {
        guard let root = MacPadEnvironment.testRoot else { fatalError("Isolated root required") }
        _ = NSApplication.shared
        let state = AppState(sessionDirectory: root.appendingPathComponent("session"))
        let document = state.active!
        document.text = "original original"
        let editor = state.surface(for: document)
        state.search = SearchOptions(query: "original", replacement: "replaced")
        // Test production scheduling seam with the actual native panel close delegate.
        let gate = SearchDeliveryGate()
        state.searchDelivery = { await gate.hold() }
        state.findPanel.present(state: state)
        state.replace(all: true)
        try await wait("replacement delivery") { await gate.entered }
        state.findPanel.close()
        precondition(!state.showFind && !state.searchIsBusy)
        await gate.release()
        for _ in 0..<10 { await Task.yield() }
        precondition(document.text == "original original", "closed panel must reject late mutation")
        state.searchDelivery = {}
        // Hidden panel Cmd-G remains supported.
        state.find()
        try await wait("hidden find completion") { !state.searchIsBusy }
        precondition(editor.textView.selectedRange().length == 8)
        for action in ["query", "selection", "close", "cancel"] {
            let gate = SearchDeliveryGate()
            state.searchDelivery = { await gate.hold() }
            state.countAllOpenMatches()
            try await wait("count delivery") { await gate.entered }
            if action == "query" { state.search.query = "absent" }
            else if action == "selection" { state.newDocument() }
            else if action == "close" { state.close(state.active!) }
            else { state.cancelSearch() }
            let feedback = state.searchFeedback
            await gate.release()
            for _ in 0..<10 { await Task.yield() }
            precondition(!state.searchIsBusy && state.searchFeedback == feedback, "stale count delivery")
        }
        // A cancelled predecessor must settle before its successor reaches delivery;
        // its late result must not clear the successor's busy flag or feedback.
        state.searchDelivery = {}
        state.search = SearchOptions(query: "new")
        let firstGate = SearchDeliveryGate()
        let secondGate = SearchDeliveryGate()
        state.searchDelivery = { await firstGate.hold() }
        state.countCurrentMatches()
        try await wait("first serialized count") { await firstGate.entered }
        state.searchDelivery = { await secondGate.hold() }
        state.countCurrentMatches()
        for _ in 0..<10 { await Task.yield() }
        let earlySecond = await secondGate.entered
        precondition(!earlySecond, "successor must not bypass cancelled worker")
        await firstGate.release()
        try await wait("second serialized count") { await secondGate.entered }
        precondition(state.searchIsBusy, "stale completion must not finish successor")
        await secondGate.release()
        try await wait("serialized completion") { !state.searchIsBusy }
        precondition(state.searchFeedback == LF("当前文档共 %ld 个匹配", 0))
        try await verifySearchHighlight(in: root.appendingPathComponent("highlight"))
        print("PASS search lifecycle: native close, late replacement, hidden find, query/document/cancel invalidation, serialized ownership")
    }

    @MainActor static func verifySearchHighlight(in directory: URL) async throws {
        let state = AppState(sessionDirectory: directory)
        let document = state.active!
        let original = "original original"
        document.text = original
        let editor = state.surface(for: document)
        state.search = SearchOptions(query: "original")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.orderFront(nil)
        defer { state.findPanel.close(); window.close() }

        for mode in ["light", "dark"] {
            state.settings.theme.editor.mode = mode
            editor.apply(state.settings)
            editor.select(NSRange(location: 0, length: 0))
            state.findPanel.present(state: state)
            await Task.yield()
            state.find()
            try await wait("find with panel open") { !state.searchIsBusy }
            let view = editor.textView
            let match = view.selectedRange()
            precondition(match == NSRange(location: 0, length: 8))
            precondition(view.searchMatchRanges == [NSRange(location: 0, length: 8), NSRange(location: 9, length: 8)])
            let rect = NSRect(x: 0, y: 0, width: 200, height: 55)
            func greenPixels(_ area: NSRect = rect) -> Int {
                let bitmap = view.bitmapImageRepForCachingDisplay(in: area)!
                view.cacheDisplay(in: area, to: bitmap)
                return (0..<bitmap.pixelsHigh).reduce(0) { count, y in
                    count + (0..<bitmap.pixelsWide).filter { x in
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                        return color.greenComponent - max(color.redComponent, color.blueComponent) > 0.12
                    }.count
                }
            }
            precondition(greenPixels() > 30, "search match must render visibly green with the find panel open in \(mode) mode")
            let second = NSRange(location: 9, length: 8)
            let manager = view.layoutManager!
            let glyphs = manager.glyphRange(forCharacterRange: second, actualCharacterRange: nil)
            let secondRect = manager.boundingRect(forGlyphRange: glyphs, in: view.textContainer!)
                .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
            precondition(greenPixels(secondRect) > 30, "every match must be green, including the one not currently selected")
            state.search.query = "absent"
            precondition(greenPixels() == 0, "an old search match must quit drawing green after the query changes")
            state.search.query = "original"
            editor.select(match)
            precondition(greenPixels() == 0, "ordinary selection keeps its usual color")
            state.findPanel.close()
        }
        await Task.yield()
        editor.replace(NSRange(location: 0, length: document.text.utf16.count), with: "compute COMPUTE computeIfAbsent\ncompute")
        let view = editor.textView
        for options in [
            SearchOptions(query: "compu"),
            SearchOptions(query: "compute", caseSensitive: true, wholeWord: true),
            SearchOptions(query: "compute", wholeWord: true),
            SearchOptions(query: "comp\\w+", regularExpression: true),
            SearchOptions(query: "^", regularExpression: true)
        ] {
            state.search = options
            state.find()
            try await wait("options highlighting") { !state.searchIsBusy }
            let expected = try SearchService.matches(in: document.text, options: options).filter { $0.length > 0 }
            precondition(view.searchMatchRanges == expected, "all highlights must follow actual search options: \(options) actual=\(view.searchMatchRanges) expected=\(expected) feedback=\(state.searchFeedback)")
        }
        state.search = SearchOptions(query: "compute")
        state.find()
        try await wait("before edit highlighting") { !state.searchIsBusy }
        precondition(!view.searchMatchRanges.isEmpty)
        view.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        precondition(view.searchMatchRanges.isEmpty, "edits must discard stale match offsets")
        let longText = Array(repeating: "compute value", count: 160).joined(separator: "\n")
        editor.replace(NSRange(location: 0, length: view.string.utf16.count), with: longText)
        editor.select(NSRange(location: 0, length: 0))
        state.find()
        try await wait("long-document highlights") { !state.searchIsBusy }
        precondition(view.searchMatchRanges.count == 160)
        let finalMatch = view.searchMatchRanges.last!
        view.scrollRangeToVisible(finalMatch)
        let manager = view.layoutManager!
        let glyphs = manager.glyphRange(forCharacterRange: finalMatch, actualCharacterRange: nil)
        let finalRect = manager.boundingRect(forGlyphRange: glyphs, in: view.textContainer!)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        let bitmap = view.bitmapImageRepForCachingDisplay(in: finalRect)!
        view.cacheDisplay(in: finalRect, to: bitmap)
        let green = (0..<bitmap.pixelsHigh).contains { y in
            (0..<bitmap.pixelsWide).contains { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.greenComponent - max(color.redComponent, color.blueComponent) > 0.12
            }
        }
        precondition(green, "scrolling must draw an offscreen non-current match in green")
        print("PASS search match green rendering in light and dark modes, query reset and ordinary selection")

    }
}
