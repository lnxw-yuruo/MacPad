import AppKit

@main struct ComparisonEditingSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let state = AppState()
        let left = state.active!
        left.text = "start\nleft\nend\n"
        state.newDocument()
        let right = state.active!
        right.text = "start\nright\ninserted\nend\n"
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        await model.waitForComparison()
        let split = ComparisonSplitView(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = split
        split.layoutSubtreeIfNeeded()
        split.update()
        guard let leftEditor = split.leftScroll.documentView as? NSTextView,
              let rightEditor = split.rightScroll.documentView as? NSTextView else {
            preconditionFailure("both comparison panes must be native text editors")
        }
        precondition(leftEditor.isEditable && rightEditor.isEditable)
        precondition(leftEditor.string == left.text && rightEditor.string == right.text, "alignment gaps must not become text")
        window.makeFirstResponder(leftEditor)
        leftEditor.setSelectedRange((leftEditor.string as NSString).range(of: "left"))
        leftEditor.insertText("edited 中文 😀", replacementRange: leftEditor.selectedRange())
        precondition(left.text == "start\nedited 中文 😀\nend\n", "direct input updates the original document")
        await model.waitForComparison()
        split.update()
        model.undo(.left)
        await model.waitForComparison()
        split.update()
        precondition(left.text == "start\nleft\nend\n" && leftEditor.string == left.text)
        precondition(leftEditor.selectedRange() == left.selection, "native undo restores the canonical source selection")
        // Native deletion and multi-line insertion use source character ranges.
        leftEditor.setSelectedRange((leftEditor.string as NSString).range(of: "left"))
        leftEditor.insertText("A\n中文😀\nB", replacementRange: leftEditor.selectedRange())
        precondition(left.text == "start\nA\n中文😀\nB\nend\n")
        leftEditor.setSelectedRange((leftEditor.string as NSString).range(of: "中文😀"))
        leftEditor.deleteBackward(nil)
        precondition(left.text == "start\nA\n\nB\nend\n")
        model.undo(.left)
        await model.waitForComparison(); split.update()
        precondition(left.text.contains("中文😀"))
        model.undo(.left)
        await model.waitForComparison(); split.update()
        precondition(left.text == "start\nleft\nend\n")

        // Exercise NSTextView's pasteboard reader without touching the user's clipboard.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.string], owner: nil)
        precondition(pasteboard.setString("pasted\n剪贴 😀", forType: .string), "private pasteboard service must accept the fixture")
        leftEditor.setSelectedRange((leftEditor.string as NSString).range(of: "left"))
        precondition(leftEditor.readSelection(from: pasteboard, type: .string))
        precondition(left.text == "start\npasted\n剪贴 😀\nend\n", "native pasteboard insertion updates the source")
        model.undo(.left)
        await model.waitForComparison(); split.update()
        precondition(left.text == "start\nleft\nend\n", "native pasteboard insertion has canonical undo")
        // A marked sequence spanning event-loop turns is one canonical undo transaction.
        leftEditor.setSelectedRange((leftEditor.string as NSString).range(of: "left"))
        leftEditor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: leftEditor.selectedRange())
        precondition(leftEditor.hasMarkedText())
        let markedBefore = leftEditor.markedRange()
        await model.waitForComparison(); split.update()
        precondition(leftEditor.hasMarkedText() && leftEditor.markedRange() == markedBefore, "diff refresh must preserve native marked range")
        leftEditor.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: leftEditor.markedRange())
        try await Task.sleep(nanoseconds: 25_000_000)
        leftEditor.insertText("日本語", replacementRange: leftEditor.markedRange())
        precondition(!leftEditor.hasMarkedText() && left.text == "start\n日本語\nend\n")
        model.undo(.left)
        await model.waitForComparison(); split.update()
        precondition(left.text == "start\nleft\nend\n", "one undo restores the original pre-composition text")
        leftEditor.setSelectedRange(NSRange(location: 0, length: 0))
        leftEditor.setMarkedText("候", selectedRange: NSRange(location: 1, length: 0), replacementRange: leftEditor.selectedRange())
        try await Task.sleep(nanoseconds: 25_000_000)
        leftEditor.insertText("", replacementRange: leftEditor.markedRange())
        precondition(left.text == "start\nleft\nend\n", "cancelled composition restores source text")
        await model.waitForComparison(); split.update()

        // Merge then type: separate undo actions, both on the same canonical document.
        model.applyHunk(0, direction: .leftToRight)
        await model.waitForComparison(); split.update()
        let merged = right.text
        window.makeFirstResponder(rightEditor)
        rightEditor.setSelectedRange(NSRange(location: 0, length: 0))
        rightEditor.insertText("prefix\n", replacementRange: rightEditor.selectedRange())
        precondition(right.text == "prefix\n" + merged && state.selectedID == right.id)
        let canonicalUndo = rightEditor.undoManager
        model.stop()
        window.close()
        canonicalUndo?.undo()
        precondition(right.text == merged, "closing comparison leaves the original editor undo stack intact")
        print("PASS native comparison input, deletion, native pasteboard insertion, Unicode multi-line insertion, live diff, IME commit/cancel, canonical undo and close")
    }
}
