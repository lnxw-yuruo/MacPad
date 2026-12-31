import AppKit

@MainActor final class CompactJoinStorageObserver: NSObject {
    var edits: [(NSRange, Int)] = []
    @objc func record(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        edits.append((storage.editedRange, storage.changeInLength))
    }
}

@main struct CompactJoinEditorSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        guard let root = MacPadEnvironment.testRoot else {
            preconditionFailure("Run with MACPAD_TEST_ROOT; never use the user's session")
        }
        var serial = 0
        func fixture(_ text: String) -> (AppState, EditorDocument, EditorSurface) {
            serial += 1
            let state = AppState(sessionDirectory: root.appendingPathComponent("session-\(serial)"))
            let document = state.active!
            document.text = text
            document.savedText = text
            let editor = state.surface(for: document)
            editor.textView.undoManager?.removeAllActions()
            return (state, document, editor)
        }

        let original = " {\n\"na\nme\": \"a b\\n\" }\r\n中文 👩🏽‍💻\u{200B}\u{FEFF}"
        let (wholeState, whole, wholeEditor) = fixture(original)
        wholeEditor.select(NSRange(location: original.utf16.count, length: 0))
        wholeState.lineOperation(.compactJoin)
        let compact = "{\"name\":\"ab\\n\"}中文👩🏽‍💻"
        precondition(whole.text.utf8.elementsEqual(compact.utf8) && whole.isDirty)
        precondition(wholeEditor.textView.selectedRange() == NSRange(location: compact.utf16.count, length: 0))
        guard let undo = wholeEditor.textView.undoManager else { preconditionFailure("native undo manager missing") }
        precondition(undo.canUndo)
        undo.undo()
        precondition(whole.text.utf8.elementsEqual(original.utf8) && !whole.isDirty,
                     "one native undo restores every original scalar")
        precondition(!undo.canUndo && undo.canRedo, "exactly one undo action")
        undo.redo()
        precondition(whole.text.utf8.elementsEqual(compact.utf8) && !undo.canRedo)

        let (selectedState, selected, selectedEditor) = fixture("prefix \r\na b\n suffix ")
        selectedEditor.select(NSRange(location: 9, length: 3))
        let storage = selectedEditor.textView.textStorage!
        let observer = CompactJoinStorageObserver()
        NotificationCenter.default.addObserver(observer, selector: #selector(CompactJoinStorageObserver.record(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: storage)
        selectedState.lineOperation(.compactJoin)
        NotificationCenter.default.removeObserver(observer)
        let edits = observer.edits
        precondition(selected.text == "prefix \r\nab\n suffix ", "selection preserves surrounding whitespace")
        precondition(selectedEditor.textView.selectedRange() == NSRange(location: 9, length: 2))
        precondition(edits.count == 1 && edits[0].0 == NSRange(location: 9, length: 2) && edits[0].1 == -1,
                     "native text storage receives only one selected-range character edit")
        selectedEditor.textView.undoManager!.undo()
        precondition(selected.text == "prefix \r\na b\n suffix " && selectedEditor.textView.undoManager?.canUndo == false)
        selectedEditor.textView.undoManager!.redo()
        precondition(selected.text == "prefix \r\nab\n suffix ")

        let (blankState, blank, blankEditor) = fixture("a \t b")
        blankEditor.select(NSRange(location: 1, length: 3))
        blankState.lineOperation(.compactJoin)
        precondition(blank.text == "ab" && blankEditor.textView.selectedRange() == NSRange(location: 1, length: 0))
        let (noopState, noop, noopEditor) = fixture("中文😀e\u{301}")
        noopEditor.select(NSRange(location: 2, length: 0))
        noopState.lineOperation(.compactJoin)
        precondition(noop.text == "中文😀e\u{301}" && !noop.isDirty && noopEditor.textView.undoManager?.canUndo == false)
        precondition(noopEditor.textView.selectedRange() == NSRange(location: 2, length: 0))

        let (closingState, closing, _) = fixture("a b")
        closingState.beginSessionClose()
        precondition(!closingState.canEditActive)
        closingState.lineOperation(.compactJoin)
        precondition(closing.text == "a b" && !closing.isDirty)
        closingState.endSessionClose()
        let (largeState, large, _) = fixture("a b")
        large.isLargeFile = true
        largeState.lineOperation(.compactJoin)
        precondition(large.text == "a b" && !large.isDirty)
        let (readonlyState, readonly, _) = fixture("a b")
        readonly.canEdit = { false }
        readonlyState.lineOperation(.compactJoin)
        precondition(readonly.text == "a b" && !readonly.isDirty)
        let (imeState, ime, _) = fixture("a b")
        ime.externalCompositionOwner = UUID()
        ime.finishExternalComposition = {} // Simulate an owner that cannot finish yet.
        imeState.lineOperation(.compactJoin)
        precondition(ime.text == "a b" && !ime.isDirty, "pending external composition blocks replacement")
        let (multiState, multi, multiEditor) = fixture("a b\nc d")
        let carets = [NSValue(range: NSRange(location: 0, length: 0)), NSValue(range: NSRange(location: 4, length: 0))]
        multiEditor.textView.selectedRanges = carets
        multiState.lineOperation(.compactJoin)
        precondition(multi.text == "a b\nc d" && !multi.isDirty, "multiple carets must never trigger whole-file cleanup")
        precondition(multiEditor.textView.selectedRanges == carets && multiEditor.textView.undoManager?.canUndo == false)
        precondition(!multiState.message.isEmpty, "unsupported disjoint selections receive a nonmodal explanation")
        let (columnState, column, columnEditor) = fixture("a b\nc d")
        columnEditor.configureColumn(lines: 0...1, columns: 1..<2)
        let columnRanges = columnEditor.textView.selectedRanges
        columnState.lineOperation(.compactJoin)
        precondition(column.text == "a b\nc d" && columnEditor.textView.selectedRanges == columnRanges)
        precondition(columnEditor.columnSelection != nil && columnEditor.textView.undoManager?.canUndo == false)
        print("PASS AppState compact join: whole document, exact selection edit, no-op, undo/redo, permissions, large file, IME")
    }
}
