import AppKit
import Combine

@main struct FileComparisonModelSmoke {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let base = MacPadEnvironment.testRoot!
        try await fineBlocks(in: base)
        try await manualSelection(in: base)
        let state = AppState(sessionDirectory: base.appendingPathComponent("session"))
        state.settings.restoreSession = false
        let left = state.active!
        left.text = "alpha\nkeep\nomega\n"
        state.newDocument()
        let right = state.active!
        right.text = "ALPHA\nkeep\nOMEGA\n"
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        await model.waitForComparison()
        precondition(model.documents.count == state.documents.count, "comparison observes real open documents")
        precondition(model.result?.hunks.count == 2, "unsaved source text is compared")
        precondition(model.canMergeRight)
        let navigationRevision = model.comparisonRevision
        model.selectHunk(1)
        precondition(model.comparisonRevision == navigationRevision, "navigation preserves comparison source revision")
        precondition(model.selectedHunk == 1 && model.targetRow != nil)
        let equalRowNavigation = model.navigationID
        model.navigate(to: 1)
        precondition(model.selectedHunk == nil && model.targetRow == 1 && model.navigationID == equalRowNavigation + 1,
                     "overview can reveal an equal row without selecting a difference")
        model.selectHunk(1)
        model.previousDifference()
        precondition(model.selectedHunk == 0)
        model.nextDifference()
        precondition(model.selectedHunk == 1)
        model.applyHunk(0, direction: .leftToRight)
        precondition(right.text == "alpha\nkeep\nOMEGA\n" && right.isDirty)
        await model.waitForComparison()
        model.applyHunk(0, direction: .leftToRight)
        precondition(right.text == left.text)
        await model.waitForComparison()
        model.undo(.right)
        precondition(right.text == "alpha\nkeep\nOMEGA\n", "one undo reverses only the second block")
        model.undo(.right)
        precondition(right.text == "ALPHA\nkeep\nOMEGA\n", "second undo reverses first block")
        await model.waitForComparison()
        left.text = "new source"
        precondition(model.result == nil && !model.canMergeRight, "source publications immediately invalidate ranges")
        model.applyHunk(0, direction: .leftToRight)
        precondition(right.text == "ALPHA\nkeep\nOMEGA\n")
        await model.waitForComparison()
        let surface = state.surface(for: right)
        surface.textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 0, length: 0))
        precondition(surface.textView.hasMarkedText())
        await model.waitForComparison()
        let composing = right.text
        model.applyHunk(0, direction: .leftToRight)
        precondition(right.text == composing && !model.canMergeRight, "uncommitted IME input is retained")
        surface.textView.unmarkText()
        model.refresh()
        await model.waitForComparison()
        let previousUndo = model.activeUndoManager
        model.rightID = left.id
        precondition(model.activeUndoManager === previousUndo, "source switching does not retarget the last merge undo manager")
        model.rightID = right.id
        model.leftID = right.id
        precondition(model.result == nil && !model.canMergeLeft, "same tab cannot compare with itself")
        model.leftID = left.id
        await model.waitForComparison()
        right.savedText = right.text
        state.close(right)
        precondition(model.result == nil, "closing a source invalidates immediately")
        await model.waitForComparison()
        precondition(model.rightDocument == nil && !model.canMergeRight)
        state.newDocument()
        let empty = state.active!
        empty.text = ""
        model.rightID = empty.id
        left.text = "line\n"
        await model.waitForComparison()
        model.applyHunk(0, direction: .leftToRight)
        precondition(empty.text == "line\n", "empty target and EOF newline apply")
        model.undo(.right)
        precondition(empty.text.isEmpty)
        empty.isLargeFile = true
        model.refresh()
        await model.waitForComparison()
        precondition(model.result == nil && !model.status.isEmpty, "large log placeholders are rejected")
        empty.isLargeFile = false
        let file = base.appendingPathComponent("loaded.txt").standardizedFileURL.resolvingSymlinksInPath()
        try Data("disk\n".utf8).write(to: file)
        model.loadFile(file, side: .right)
        for _ in 0..<200 where model.rightDocument?.url != file { try await Task.sleep(nanoseconds: 10_000_000) }
        await model.waitForComparison()
        let loaded = model.rightDocument!
        precondition(loaded.url == file && loaded.text == "disk\n", "async open resolves canonical URL rather than active tab")
        state.selectedID = left.id
        model.applyHunk(0, direction: .leftToRight)
        precondition(state.selectedID == left.id, "applying a block does not switch the main tab")
        let beforeSave = try String(contentsOf: file, encoding: .utf8)
        precondition(beforeSave == "disk\n", "merge never writes disk")
        await model.save(.right)
        let afterSave = try String(contentsOf: file, encoding: .utf8)
        precondition(afterSave == left.text, "save uses existing safe save route for the destination rather than the active tab")
        loaded.lineEnding = .crlf
        loaded.hasBOM = true
        left.text = "metadata retained\n"
        await model.waitForComparison()
        model.applyHunk(0, direction: .leftToRight)
        precondition(loaded.lineEnding == .crlf && loaded.hasBOM && loaded.encoding == .utf8, "merge preserves destination encoding and disk newline metadata")
        await model.save(.right)
        let encoded = try Data(contentsOf: file)
        precondition(encoded == Data([0xef, 0xbb, 0xbf]) + Data("metadata retained\r\n".utf8), "destination save honors BOM and CRLF")
        let anotherFile = base.appendingPathComponent("pending.txt").standardizedFileURL.resolvingSymlinksInPath()
        try Data("pending disk".utf8).write(to: anotherFile)
        model.loadFile(anotherFile, side: .right)
        left.text = "cancels pending selection"
        for _ in 0..<200 where !state.documents.contains(where: { $0.url == anotherFile }) { try await Task.sleep(nanoseconds: 10_000_000) }
        await model.waitForComparison()
        precondition(model.rightID == loaded.id, "source changes invalidate pending open selection")
        left.text = "binary\0content"
        await model.waitForComparison()
        precondition(model.result == nil && !model.status.isEmpty, "NUL content receives a clear unsupported text status")
        left.text = "line\n"
        model.refresh()
        await model.waitForComparison()
        model.swapSides()
        await model.waitForComparison()
        precondition(model.leftID == loaded.id && model.rightID == left.id)
        let missing = base.appendingPathComponent("missing-file.txt")
        model.loadFile(missing, side: .right)
        precondition(model.result == nil && !model.canMergeRight)
        await model.waitForComparison()
        let openError = model.status
        try await Task.sleep(nanoseconds: 150_000_000)
        precondition(!openError.isEmpty && model.status == openError && model.result == nil && !model.canMergeRight, "failed file opens preserve their status and cannot fall back to old comparison")
        model.stop()
        left.text = "after close"
        await model.waitForComparison()
        precondition(model.result == nil)
        precondition(state.prepareTermination())
        try await directInput(in: base)
        try await sessionTransitionGate(in: base)
        try await cheapMergePermissions(in: base)
        try await metadataRelays(in: base)
        try await stableHunkSelection(in: base)
        print("File comparison model smoke passed")
    }

    @MainActor static func fineBlocks(in base: URL) async throws {
        let state = AppState(sessionDirectory: base.appendingPathComponent("fine-blocks"))
        let left = state.active!
        left.text = (0..<1800).map { "field\($0)=old" }.joined(separator: "\n")
        state.newDocument()
        let right = state.active!
        let original = (0..<1800).map { $0 % 3 == 0 ? "field\($0)=new" : "field\($0)=old" }.joined(separator: "\n")
        right.text = original
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id; model.rightID = right.id
        await model.waitForComparison()
        precondition(model.result?.hunks.count == 600)
        model.applyHunk(200, direction: .leftToRight)
        await model.waitForComparison()
        precondition(model.result?.hunks.count == 599)
        var expected = original.components(separatedBy: "\n")
        expected[600] = "field600=old"
        precondition(right.text == expected.joined(separator: "\n"), "one fine block must change only its own field")
        model.undo(.right)
        await model.waitForComparison()
        precondition(right.text == original && model.result?.hunks.count == 600, "fine block merge has one canonical undo")
        model.stop()
    }

    @MainActor static func manualSelection(in base: URL) async throws {
        let state = AppState(sessionDirectory: base.appendingPathComponent("manual-selection"))
        let original = state.active!
        original.text = "existing unsaved draft"
        state.newDocument()
        let model = FileComparisonModel(state: state, settings: state.settings)
        precondition(model.leftID == nil && model.rightID == nil, "opening comparison must not choose any existing tab")
        await model.waitForComparison()
        precondition(model.result == nil && !model.canMergeLeft && !model.canMergeRight)
        let folder = base.appendingPathComponent("manual-files").standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = folder.appendingPathComponent("left.txt"), b = folder.appendingPathComponent("right.txt")
        try Data("left from disk\n".utf8).write(to: a)
        try Data("right from disk\n".utf8).write(to: b)
        model.loadFile(a, side: .left)
        for _ in 0..<200 where model.leftDocument?.url != a { try await Task.sleep(nanoseconds: 10_000_000) }
        await model.waitForComparison()
        precondition(model.leftDocument?.text == "left from disk\n" && model.rightID == nil && model.result == nil, "choosing one disk file must leave the other side empty")
        model.loadFile(b, side: .right)
        for _ in 0..<200 where model.rightDocument?.url != b { try await Task.sleep(nanoseconds: 10_000_000) }
        await model.waitForComparison()
        precondition(model.result?.hunks.count == 1 && model.rightDocument?.text == "right from disk\n")
        let count = state.documents.count
        let leftID = model.leftID
        model.loadFile(a, side: .left)
        await model.waitForComparison()
        precondition(model.leftID == leftID && state.documents.count == count, "selecting an already open disk file reuses its original document")
        model.leftID = nil
        await model.waitForComparison()
        state.newDocument()
        await Task.yield()
        precondition(model.leftID == nil && model.rightDocument?.url == b && model.result == nil, "document membership changes must not fill an unselected side")
        precondition(original.text == "existing unsaved draft")
        model.stop()
        let reopened = FileComparisonModel(state: state, settings: state.settings)
        precondition(reopened.leftID == nil && reopened.rightID == nil, "new comparison does not inherit the previous source choices")
        reopened.stop()
        precondition(state.prepareTermination())
    }

    @MainActor static func directInput(in base: URL) async throws {
        let state = AppState(sessionDirectory: base.appendingPathComponent("direct-input"))
        state.settings.restoreSession = false
        let left = state.active!
        left.text = "a😀z"
        state.newDocument()
        let right = state.active!
        right.text = "right"
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        let leftSurface = state.surface(for: left)
        let undo = model.inputUndoManager(.left, documentID: left.id)!
        undo.groupsByEvent = false
        precondition(model.canEditSource(.left, documentID: left.id))
        precondition(model.replaceSourceText(.right, documentID: right.id, expectedText: "right", newText: "RIGHT\n", selection: NSRange(location: 6, length: 0)))
        precondition(right.text == "RIGHT\n" && left.text == "a😀z", "each editable pane targets its own document")
        precondition(!model.replaceSourceText(.left, documentID: right.id, expectedText: right.text, newText: "bad", selection: NSRange(location: 0, length: 0)))
        precondition(!model.replaceSourceText(.left, documentID: left.id, expectedText: "stale", newText: "bad", selection: NSRange(location: 0, length: 0)))
        precondition(model.replaceSourceText(.left, documentID: left.id, expectedText: "a😀z", newText: "a😁z", selection: NSRange(location: 3, length: 0)))
        precondition(left.text == "a😁z" && leftSurface.textView.string == left.text && left.selection.location == 3)
        model.focusInput(.left, documentID: left.id)
        precondition(state.selectedID == left.id && model.activeUndoManager === undo)
        model.selectInputRange(.left, documentID: left.id, range: NSRange(location: 1, length: 2))
        precondition(left.selection == NSRange(location: 1, length: 2))
        undo.undo()
        precondition(left.text == "a😀z")
        undo.removeAllActions()
        let owner = UUID()
        precondition(model.beginInputComposition(.left, documentID: left.id, owner: owner, finish: {}))
        precondition(left.externalCompositionOwner == owner && model.activeUndoManager == nil)
        precondition(!leftSurface.textView.shouldChangeText(in: NSRange(location: 0, length: 0), replacementString: "bad"))
        precondition(!model.canEditSource(.left, documentID: left.id))
        precondition(model.replaceSourceText(.left, documentID: left.id, expectedText: "a😀z", newText: "ni", selection: NSRange(location: 2, length: 0), owner: owner))
        await Task.yield()
        precondition(!undo.canUndo, "composition updates do not register intermediate undo")
        precondition(model.replaceSourceText(.left, documentID: left.id, expectedText: "ni", newText: "你", selection: NSRange(location: 1, length: 0), owner: owner))
        model.endInputComposition(documentID: left.id, owner: owner)
        precondition(left.externalCompositionOwner == nil && undo.canUndo)
        undo.undo()
        precondition(left.text == "a😀z" && !undo.canUndo, "one canonical undo restores precomposition text")
        undo.redo()
        precondition(left.text == "你")
        undo.removeAllActions()
        let cancelledOwner = UUID()
        precondition(model.beginInputComposition(.left, documentID: left.id, owner: cancelledOwner, finish: {}))
        precondition(model.replaceSourceText(.left, documentID: left.id, expectedText: "你", newText: "temporary", selection: NSRange(location: 9, length: 0), owner: cancelledOwner))
        precondition(model.replaceSourceText(.left, documentID: left.id, expectedText: "temporary", newText: "你", selection: NSRange(location: 1, length: 0), owner: cancelledOwner))
        model.endInputComposition(documentID: left.id, owner: cancelledOwner)
        precondition(!undo.canUndo, "cancelled composition creates no undo action")
        precondition(model.replaceSourceText(.left, documentID: left.id, expectedText: "你", newText: "a😀z", selection: NSRange(location: 4, length: 0)))
        let switchedOwner = UUID()
        var didFinish = false
        precondition(model.beginInputComposition(.left, documentID: left.id, owner: switchedOwner, finish: { [weak model] in
            didFinish = true
            model?.endInputComposition(documentID: left.id, owner: switchedOwner)
        }))
        model.leftID = right.id
        precondition(didFinish && left.externalCompositionOwner == nil, "source switch finishes old composition before changing identity")
        model.leftID = left.id
        model.stop()
        undo.undo()
        precondition(left.text == "你", "canonical undo survives closing comparison")
        precondition(!model.replaceSourceText(.left, documentID: left.id, expectedText: left.text, newText: "bad", selection: NSRange(location: 0, length: 0)))
        precondition(state.prepareTermination())
    }

    @MainActor static func stableHunkSelection(in base: URL) async throws {
        let state = AppState(sessionDirectory: base.appendingPathComponent("stable-selection"))
        state.settings.restoreSession = false
        let left = state.active!
        left.text = "one\nkeep1\ntwo\nkeep2\nthree\n"
        state.newDocument()
        let right = state.active!
        right.text = "ONE\nkeep1\nTWO\nkeep2\nTHREE\n"
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        await model.waitForComparison()
        precondition(model.result?.hunks.count == 3)
        let navigation = model.navigationID
        let targetRow = model.targetRow
        model.selectHunk(2, reveal: false)
        precondition(model.selectedHunk == 2 && model.navigationID == navigation && model.targetRow == targetRow, "mouse selection does not trigger a reveal or scroll jump")
        model.applyHunk(1, direction: .leftToRight)
        await model.waitForComparison()
        precondition(model.result?.hunks.count == 2 && model.selectedHunk == 1, "applying a middle block keeps the next remaining block selected")
        model.rightID = nil
        model.rightID = right.id
        await model.waitForComparison()
        precondition(model.selectedHunk == 0, "source identity changes reset preferred block")
        model.selectHunk(1)
        model.applyHunk(1, direction: .leftToRight)
        await model.waitForComparison()
        precondition(model.result?.hunks.count == 1 && model.selectedHunk == 0, "preferred block clamps after the final remaining block shrinks")
        model.stop()
        precondition(state.prepareTermination())
    }

    @MainActor static func metadataRelays(in base: URL) async throws {
        let folder = base.appendingPathComponent("metadata-files").standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("before.txt")
        try Data("original".utf8).write(to: original)
        let state = AppState(sessionDirectory: base.appendingPathComponent("metadata-session"))
        state.settings.restoreSession = false
        let left = state.active!
        left.text = "replacement"
        state.workspace.open(folder)
        await state.workspace.waitForLoads()
        state.open(original)
        for _ in 0..<200 where state.active?.url != original { try await Task.sleep(nanoseconds: 10_000_000) }
        let right = state.active!
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        await model.waitForComparison()
        let revision = model.comparisonRevision
        var changes = 0
        let observation = model.objectWillChange.sink { changes += 1 }
        let node = state.workspace.root!.children!.first { $0.url == original }!
        let renamed = try state.renameWorkspaceItem(node, to: "after.txt")
        precondition(changes > 0, "workspace rename relays metadata to comparison picker and path caption")
        precondition(model.comparisonRevision == revision && model.result != nil && model.canMergeRight, "metadata updates preserve settled comparison ranges")
        model.applyHunk(0, direction: .leftToRight)
        precondition(right.url == renamed && right.isDirty && right.text == left.text, "merge retains renamed destination identity")
        await model.waitForComparison()
        let saveRevision = model.comparisonRevision
        changes = 0
        let didSave = await state.save(right)
        precondition(didSave, "main window saves the renamed comparison destination")
        precondition(changes >= 2 && !right.isDirty, "main save relays URL and saved text changes for picker dirty markers")
        precondition(model.comparisonRevision == saveRevision && model.result != nil, "main save does not invalidate text comparison")
        let saved = try String(contentsOf: renamed, encoding: .utf8)
        precondition(saved == left.text && !FileManager.default.fileExists(atPath: original.path), "save uses renamed URL")
        changes = 0
        right.encoding = .utf8
        right.lineEnding = .crlf
        right.hasBOM = true
        right.savedText = right.text
        precondition(changes == 4 && model.comparisonRevision == saveRevision, "only narrow dirty metadata streams relay without recomparison")
        changes = 0
        right.selection = NSRange(location: 0, length: 0)
        precondition(changes == 0, "caret metadata must not trigger comparison picker work")
        withExtendedLifetime(observation) {}
        model.stop()
        precondition(state.prepareTermination())
    }

    @MainActor static func cheapMergePermissions(in base: URL) async throws {
        let state = AppState(sessionDirectory: base.appendingPathComponent("permissions"))
        state.settings.restoreSession = false
        let left = state.active!
        let prefix = String(repeating: "a", count: 4 * 1024 * 1024)
        left.text = prefix + "left"
        state.newDocument()
        let right = state.active!
        right.text = prefix + "right"
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        await model.waitForComparison()
        let started = Date()
        for _ in 0..<128 {
            precondition(model.canMergeLeft && model.canMergeRight)
            precondition(Date().timeIntervalSince(started) < 1, "permission getters must not rescan multi-MiB source buffers")
        }
        print("128 merge permission pairs: \(Date().timeIntervalSince(started))s")
        let sourceRevision = model.comparisonRevision
        left.text = "edited immediately"
        precondition(model.comparisonRevision != sourceRevision, "source edits advance comparison revision")
        precondition(!model.canMergeLeft && !model.canMergeRight && model.result == nil, "cheap permission checks still invalidate synchronously on edits")
        model.stop()
        precondition(state.prepareTermination())
    }

    @MainActor static func sessionTransitionGate(in base: URL) async throws {
        let state = AppState(sessionDirectory: base.appendingPathComponent("transition-gate"))
        state.settings.restoreSession = false
        let left = state.active!
        left.text = "updated"
        state.newDocument()
        let right = state.active!
        right.text = "original"
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        await model.waitForComparison()
        precondition(model.canMergeRight)
        let owner = UUID()
        precondition(model.beginInputComposition(.right, documentID: right.id, owner: owner, finish: {}))
        state.beginSessionClose()
        model.endInputComposition(documentID: right.id, owner: owner)
        precondition(right.externalCompositionOwner == nil, "session transition still permits clearing composition ownership")
        model.applyHunk(0, direction: .leftToRight)
        await model.save(.right)
        precondition(!model.canEditSource(.right, documentID: right.id))
        precondition(!model.replaceSourceText(.right, documentID: right.id, expectedText: "original", newText: "bad", selection: NSRange(location: 0, length: 0)))
        precondition(right.text == "original" && !model.canMergeRight && model.activeUndoManager == nil, "session transition blocks mutation and save")
        state.endSessionClose()
        precondition(model.canEditSource(.right, documentID: right.id))
        model.stop()
        precondition(state.prepareTermination())
    }
}
