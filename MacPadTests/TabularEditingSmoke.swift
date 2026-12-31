import AppKit
@main struct TabularEditingSmoke {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        guard let root = MacPadEnvironment.testRoot else { preconditionFailure("Use isolated MACPAD_TEST_ROOT") }
        func merged(_ source: String, _ clip: String, _ selection: NSRange? = nil) throws -> String {
            let edit = try TabularText.append(source: source, selection: selection ?? NSRange(location: source.utf16.count, length: 0), clipboard: clip)
            return (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        }
        precondition(try! merged("a\tb\nc", " x \ty\nz\t") == "a\tb\t x \ty\nc\t\tz\t")
        precondition(try! merged("中文\t😀\r\ne\u{301}\t\r\n", "1\r\n2\r\n") == "中文\t😀\t1\r\ne\u{301}\t\t2\r\n")
        precondition(try! merged("a\rb\r\rSUFFIX", "x\ry\rz", NSRange(location: 2, length: 0)) == "a\tx\rb\ty\r\tz\r\rSUFFIX")
        precondition(try! merged("a\tb\nc", "x") == "a\tb\tx\nc\t\t")
        precondition(try! merged("a\nb\nc", "x", NSRange(location: 2, length: 2)) == "a\nb\tx\nc")
        precondition(try! merged("a\nb", "x\n\ny") == "a\tx\nb\t\n\ty")
        precondition(try! merged("a\nb\r\n\r\nSUFFIX", "x\ny\nz", NSRange(location: 2, length: 0)) == "a\tx\nb\ty\r\n\tz\r\n\r\nSUFFIX")
        precondition(!TabularText.simpleTable("\"a\nb\"\tx\nc\td"))
        for bad in ["\"a\nb\"\tx", "\"a\tb\"\tx"] {
            do { _ = try merged("a\nb", bad); preconditionFailure("quoted cell must refuse") }
            catch TabularText.Failure.quotedSeparator { }
        }
        do { _ = try merged("a\nb", "x\ny", NSRange(location: 0, length: 2)); preconditionFailure("selection overflow") }
        catch TabularText.Failure.selectionOverflow { }
        do { _ = try merged("a", String(repeating: "x", count: TabularText.clipboardLimit+1)); preconditionFailure("budget") }
        catch TabularText.Failure.budget { }
        do { _ = try merged(String(repeating: "x", count: TabularText.sourceLimit+1), "a"); preconditionFailure("source budget") }
        catch TabularText.Failure.budget { }
        do { _ = try merged(Array(repeating: Array(repeating: "", count: 127).joined(separator: "\t"), count: 9999).joined(separator: "\n"), "x"); preconditionFailure("cells budget") }
        catch TabularText.Failure.budget { }

        let exactCellBudget = String(repeating: Array(repeating: "x", count: 20).joined(separator: "\t") + "\n", count: 10_000)
        precondition((try? TabularText.rows(exactCellBudget, limit: TabularText.clipboardLimit)) != nil, "terminal record delimiter adds no real cell")
        var serial = 0
        var retainedStates: [AppState] = []
        func fixture(_ text: String) -> (AppState, EditorDocument, EditorSurface) {
            serial += 1
            let state = AppState(sessionDirectory: root.appendingPathComponent("session-\(serial)"))
            retainedStates.append(state)
            let document = state.active!; document.text = text; document.savedText = text
            let surface = state.surface(for: document)
            surface.textView.undoManager?.removeAllActions()
            return (state, document, surface)
        }
        func settle(_ surface: EditorSurface) {
            let until = Date().addingTimeInterval(3)
            let rev = surface.tabular.revision
            while surface.tabular.revision == rev && Date() < until { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
            surface.textView.layoutManager!.ensureLayout(for: surface.textView.textContainer!)
        }
        var qualityFailures: [String] = []
        let rectangleText = "a\t1\nlong\t2"
        let (_, rectangleDocument, rectangleSurface) = fixture(rectangleText)
        rectangleSurface.configureColumn(lines: 0...1, columns: 0..<1)
        let primaryRectangleRange = rectangleSurface.textView.selectedRange()
        rectangleDocument.tableAlignment = true; settle(rectangleSurface)
        if rectangleSurface.columnSelection != nil || rectangleSurface.textView.selectedRanges.count != 1 { qualityFailures.append("enabling table mode retains incompatible rectangle") }
        if rectangleDocument.text != rectangleText { qualityFailures.append("display toggle changed text") }
        rectangleSurface.textView.insertText("Z", replacementRange: rectangleSurface.textView.selectedRange())
        if rectangleDocument.text != (rectangleText as NSString).replacingCharacters(in: primaryRectangleRange, with: "Z") { qualityFailures.append("typing still uses fixed-tab rectangle after enabling") }
        let (_, deleteRectangleDocument, deleteRectangleSurface) = fixture(rectangleText)
        deleteRectangleSurface.configureColumn(lines: 0...1, columns: 0..<1)
        let deletePrimary = deleteRectangleSurface.textView.selectedRange()
        deleteRectangleDocument.tableAlignment = true; settle(deleteRectangleSurface)
        deleteRectangleSurface.textView.deleteBackward(nil)
        if deleteRectangleDocument.text != (rectangleText as NSString).replacingCharacters(in: deletePrimary, with: "") { qualityFailures.append("delete still uses fixed-tab rectangle after enabling") }
        let mixedDirectionText = "مرحبا\t1\na\t2"
        let (_, bidiDocument, bidiSurface) = fixture(mixedDirectionText)
        bidiDocument.tableAlignment = true; settle(bidiSurface)
        let bidiManager = bidiSurface.textView.layoutManager!
        func bidiX(_ token: String) -> CGFloat {
            bidiManager.ensureLayout(for: bidiSurface.textView.textContainer!)
            return bidiManager.location(forGlyphAt: bidiManager.glyphIndexForCharacter(at: (mixedDirectionText as NSString).range(of: token).location)).x
        }
        if abs(bidiX("1")-bidiX("2")) >= 1 { qualityFailures.append("RTL/LTR rows use different column coordinates") }
        if bidiDocument.text != mixedDirectionText { qualityFailures.append("bidi display rewrote Unicode") }
        precondition(qualityFailures.isEmpty, "QUALITY RED: " + qualityFailures.joined(separator: "; "))
        let original = "short\t1\na very very long value\t2\n中文😀e\u{301}\t3\n\t4"
        let (state, document, surface) = fixture(original)
        let pb = NSPasteboard(name: .init("MacPad-tabular-\(UUID())"))
        defer { pb.releaseGlobally() }
        surface.textView.tabularPasteboard = pb
        surface.textView.toggleTableAlignment(); settle(surface)
        precondition(document.tableAlignment && surface.tabular.isActive && !surface.effectiveWrap)
        precondition(document.text == original && !document.isDirty, "alignment preserves bytes and clean state")
        func columnX(_ token: String) -> CGFloat {
            let manager = surface.textView.layoutManager!
            manager.ensureLayout(for: surface.textView.textContainer!)
            return manager.location(forGlyphAt: manager.glyphIndexForCharacter(at: (surface.textView.string as NSString).range(of: token).location)).x
        }
        let positions = ["1", "2", "3", "4"].map(columnX)
        precondition(positions.allSatisfy { abs($0-positions[0]) < 1 }, "actual TextKit glyphs share one column")
        let revision = surface.tabular.revision
        surface.select(NSRange(location: original.utf16.count, length: 0))
        surface.scrollView.contentView.scroll(to: NSPoint(x: 20, y: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        precondition(surface.tabular.revision == revision && columnX("1") == positions[0], "selection/scroll never relayout")
        let oldFontX = columnX("1")
        surface.settings.fontSize += 6; surface.apply(surface.settings); settle(surface)
        precondition(columnX("1") > oldFontX && abs(columnX("1")-columnX("2")) < 1)
        surface.textView.toggleTableAlignment()
        precondition(!surface.tabular.isActive && surface.effectiveWrap == surface.settings.wrap)
        pb.clearContents(); pb.setString("x\ny\nz\nw", forType: .string)
        surface.textView.appendTableColumns(); settle(surface)
        precondition(document.text == "short\t1\tx\na very very long value\t2\ty\n中文😀e\u{301}\t3\tz\n\t4\tw", "bottom caret pairs clipboard with first row")
        let undo = surface.textView.undoManager!
        precondition(undo.canUndo); undo.undo()
        precondition(document.text == original && !undo.canUndo && undo.canRedo)
        undo.redo(); precondition(document.text.hasSuffix("4\tw") && !undo.canRedo)
        document.canEdit = { false }; let unchanged = document.text
        precondition(!surface.appendTabular("locked") && document.text == unchanged)
        document.canEdit = { true }
        document.externalCompositionOwner = UUID()
        precondition(!surface.appendTabular("ime") && document.text == unchanged)
        document.externalCompositionOwner = nil
        surface.textView.selectedRanges = [NSValue(range: NSRange(location: 0, length: 0)), NSValue(range: NSRange(location: 2, length: 0))]
        precondition(!surface.appendTabular("multi") && document.text == unchanged)
        surface.textView.setSelectedRange(NSRange(location: 0, length: 0))
        surface.textView.setMarkedText("中", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        precondition(!surface.appendTabular("ime"))
        let composedWrap = surface.effectiveWrap
        let marked = surface.textView.markedRange()
        let composedAttributes = surface.textView.textStorage!.attributes(at: marked.location, effectiveRange: nil) as NSDictionary
        surface.textView.toggleTableAlignment()
        precondition(surface.effectiveWrap == composedWrap && surface.textView.markedRange() == marked)
        precondition(composedAttributes.isEqual(to: surface.textView.textStorage!.attributes(at: marked.location, effectiveRange: nil)))
        surface.textView.unmarkText()
        precondition(!surface.tabular.isActive && surface.effectiveWrap == surface.settings.wrap)
        surface.textView.toggleTableAlignment(); settle(surface)
        let externalOwner = UUID()
        precondition(surface.beginExternalComposition(owner: externalOwner, finish: {}))
        let externalWrap = surface.effectiveWrap
        surface.textView.toggleTableAlignment()
        precondition(surface.tabular.isActive && surface.effectiveWrap == externalWrap)
        surface.endExternalComposition(owner: externalOwner)
        precondition(!surface.tabular.isActive && surface.effectiveWrap == surface.settings.wrap)
        surface.textView.toggleTableAlignment(); settle(surface)
        state.message = "synthetic unrelated save failure"
        surface.tabularNotice = ""
        precondition(state.message == "synthetic unrelated save failure", "clearing table notices preserves unrelated errors")
        let (_, pasteDocument, pasted) = fixture("")
        pb.clearContents(); pb.setString("a\tb\nc\td\n", forType: .string)
        pb.setString("a\tb\nc\td\n", forType: .init("public.utf8-tab-separated-values-text"))
        precondition(pasted.textView.readSelection(from: pb, type: .string)); pasted.textView.didChangeText(); settle(pasted)
        precondition(pasteDocument.text == "a\tb\nc\td\n" && pasteDocument.tableAlignment)
        let (_, codeDocument, code) = fixture("")
        pb.clearContents(); pb.setString("a\tb\nc\td", forType: .string)
        precondition(code.textView.readSelection(from: pb, type: .string)); code.textView.didChangeText(); precondition(!codeDocument.tableAlignment)
        let data = try JSONEncoder().encode(document.snapshot())
        precondition(try! JSONDecoder().decode(DocumentSnapshot.self, from: data).tableAlignment == true)
        var legacy = try JSONSerialization.jsonObject(with: data) as! [String: Any]; legacy.removeValue(forKey: "tableAlignment")
        let old = try JSONDecoder().decode(DocumentSnapshot.self, from: JSONSerialization.data(withJSONObject: legacy))
        precondition(old.tableAlignment == nil)
        let (_, htmlDocument, htmlSurface) = fixture("")
        pb.clearContents(); pb.setString("a\tb\nc\td", forType: .string)
        pb.setString("<table><tr><td>a</td></tr></table><img src='https://invalid.test/never-load'>", forType: .html)
        precondition(htmlSurface.textView.readSelection(from: pb, type: .string)); htmlSurface.textView.didChangeText(); settle(htmlSurface)
        precondition(htmlDocument.tableAlignment, "bounded HTML table marker recognizes spreadsheet clipboard without executing HTML")
        let (_, nonTableDocument, nonTableSurface) = fixture("")
        pb.clearContents(); pb.setString("a\tb\nc\td", forType: .string); pb.setString("<pre>code</pre>", forType: .html)
        precondition(nonTableSurface.textView.readSelection(from: pb, type: .string)); nonTableSurface.textView.didChangeText(); precondition(!nonTableDocument.tableAlignment)
        let (_, guardDocument, guarded) = fixture("a\nb")
        guardDocument.isLargeFile = true; precondition(!guarded.appendTabular("x")); guardDocument.isLargeFile = false
        guarded.select(NSRange(location: 0, length: 2))
        precondition(!guarded.appendTabular("x\ny") && guardDocument.text == "a\nb" && guarded.textView.undoManager?.canUndo == false)
        precondition(!guarded.appendTabular("\"x\ny\"\tz") && guardDocument.text == "a\nb" && guarded.textView.undoManager?.canUndo == false)
        let (_, budgetDocument, budgetSurface) = fixture(String(repeating: "x", count: 524_289))
        budgetDocument.tableAlignment = true
        precondition(!budgetSurface.tabular.isActive && !budgetSurface.tabularNotice.isEmpty && budgetSurface.effectiveWrap == budgetSurface.settings.wrap)
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let menu = guarded.textView.menu(for: event)!
        let item = menu.items.first { $0.action == #selector(EditorTextView.toggleTableAlignment) }!
        precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
        settle(guarded); precondition(guardDocument.tableAlignment)
        let appendItem = menu.items.first { $0.action == #selector(EditorTextView.appendTableColumns) }!
        guarded.textView.tabularPasteboard = pb; guarded.select(NSRange(location: 2, length: 0))
        pb.clearContents(); pb.setString("x\ny", forType: .string)
        precondition(NSApp.sendAction(appendItem.action!, to: appendItem.target, from: appendItem))
        precondition(guardDocument.text == "a\tx\nb\ty")
        let journalDirectory = root.appendingPathComponent("restored-tabular-session")
        var journal: SessionJournal? = try SessionJournal(directory: journalDirectory)
        var restoreSnapshot = document.snapshot()
        let wideCell = String(repeating: "W", count: 80)
        restoreSnapshot.text = wideCell + "\tx\nx\t" + wideCell
        restoreSnapshot.savedText = restoreSnapshot.text
        restoreSnapshot.scrollOffsetX = 800
        try journal!.upsert(restoreSnapshot); try journal!.checkpoint(); journal = nil
        let restoredState = AppState(sessionDirectory: journalDirectory)
        retainedStates.append(restoredState)
        precondition(restoredState.active?.tableAlignment == true && restoredState.active?.text == restoreSnapshot.text)
        let restoredSurface = restoredState.surface(for: restoredState.active!)
        let attachment = restoredSurface.beginAttachment()
        restoredSurface.scrollView.frame = NSRect(x: 0, y: 0, width: 240, height: 100)
        restoredSurface.restoreViewport(to: attachment.offset, attachment: attachment.id)
        precondition(restoredState.active!.scrollX == 800, "pending table measurement must preserve requested horizontal viewport")
        let restoredX = restoredState.active!.scrollX
        settle(restoredSurface); precondition(restoredSurface.tabular.isActive)
        precondition(abs(restoredState.active!.scrollX-restoredX) < 1 && abs(restoredSurface.scrollView.contentView.bounds.origin.x-800) < 1, "final distributed column maxima restore exact requested viewport")
        withExtendedLifetime(retainedStates) {}
        _ = state
        if CommandLine.arguments.contains("--ui") {
            pasted.textView.tabularPasteboard = pb
            pb.clearContents(); pb.setString("Added column\nsynthetic A\nsynthetic B\nsynthetic C\nsynthetic D", forType: .string)
            pasted.select(NSRange(location: 0, length: pasteDocument.text.utf16.count))
            _ = pasted.replace(NSRange(location: 0, length: pasteDocument.text.utf16.count), with: "Name\tCity\tValue\nShort\t上海\t1\nA much longer synthetic name\tTokyo 東京\t200\nEmoji 👩🏽‍💻\tParis\t3\n\tEmpty first cell\t4")
            settle(pasted)
            let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 900, height: 520), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "MacPad — Synthetic Table Test"; window.contentView = pasted.scrollView
            window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            print("UI READY: private synthetic fixture only"); fflush(stdout)
            NSApp.run()
        }
        print("PASS tabular model, TextKit columns, menus, wrap/font, selection stability, private paste, undo/redo, gates, session compatibility")
    }
}
