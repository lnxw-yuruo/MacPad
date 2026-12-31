import AppKit
import SwiftUI

@main struct FileComparisonLayoutSmoke {
    @MainActor static func settle(_ duration: TimeInterval = 0.08) {
        let end = Date().addingTimeInterval(duration)
        while Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
    }
    @MainActor static func waitForResult(_ model: FileComparisonModel) {
        let end = Date().addingTimeInterval(8)
        while (model.isComputing || model.result == nil) && Date() < end { settle(0.02) }
        precondition(model.result != nil && !model.isComputing, "real asynchronous comparison must finish")
    }
    @MainActor static func assertHostedAlignment(_ host: NSView, model: FileComparisonModel, context: String, inspectGlyphs: Bool = true) {
        func findSplit(_ view: NSView) -> ComparisonSplitView? {
            if let split = view as? ComparisonSplitView { return split }
            return view.subviews.lazy.compactMap { findSplit($0) }.first
        }
        guard let split = findSplit(host), let result = model.result else { preconditionFailure("hosted comparison must expose native split") }
        let left = split.leftRows, right = split.rightRows
        let clips = "leftClip=\(split.leftScroll.contentView.bounds) rightClip=\(split.rightScroll.contentView.bounds) leftFrame=\(left.frame) rightFrame=\(right.frame) leftInset=\(left.textContainerOrigin) rightInset=\(right.textContainerOrigin)"
        precondition(left.frame.origin == .zero && right.frame.origin == .zero, "hosted document origin drift \(context): \(clips)")
        precondition(abs(split.leftScroll.contentView.bounds.minY - split.rightScroll.contentView.bounds.minY) < 1, "hosted clip drift \(context): \(clips)")
        guard inspectGlyphs else { return }
        let lm = left.layoutManager!, rm = right.layoutManager!
        let first = max(0, Int(max(0, split.leftScroll.contentView.bounds.minY - ComparisonRowsView.baseInset) / split.rowHeight))
        let last = min(result.rows.count, Int(ceil(max(0, split.leftScroll.contentView.bounds.maxY - ComparisonRowsView.baseInset) / split.rowHeight)) + 1)
        guard first < last else { return }
        for index in first..<last {
            let row = result.rows[index]
            guard let l = row.leftLine, let r = row.rightLine else { continue }
            let lg = lm.glyphIndexForCharacter(at: result.leftLines[l].range.location)
            let rg = rm.glyphIndexForCharacter(at: result.rightLines[r].range.location)
            let ly = lm.lineFragmentUsedRect(forGlyphAt: lg, effectiveRange: nil).minY + left.textContainerOrigin.y
            let ry = rm.lineFragmentUsedRect(forGlyphAt: rg, effectiveRange: nil).minY + right.textContainerOrigin.y
            let leftScreen = left.convert(NSPoint(x: 0, y: ly), to: host).y
            let rightScreen = right.convert(NSPoint(x: 0, y: ry), to: host).y
            precondition(abs(leftScreen - rightScreen) < 1, "hosted glyph drift \(context) row=\(index) sourceLines=\(l),\(r) docY=\(ly),\(ry) screenY=\(leftScreen),\(rightScreen) \(clips)")
        }
    }
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let state = AppState()
        state.newDocument()
        let left = state.documents.last!
        state.newDocument()
        let right = state.documents.last!
        let tail = (0..<300).map { "shared \($0)" }.joined(separator: "\n")
        left.text = "start\r\nleft\r\n" + String(repeating: "😀", count: 3000) + "\r\n" + tail
        right.text = "start\nright\ninserted\n" + String(repeating: "😀", count: 3000) + "\n" + tail.replacingOccurrences(of: "shared 2\n", with: "changed 2\n")
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id
        model.rightID = right.id
        waitForResult(model)
        let split = ComparisonSplitView(model: model)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = split
        split.layoutSubtreeIfNeeded()
        split.update()
        precondition(split.leftRows.isAccessibilityElement() && split.rightRows.isAccessibilityElement(), "compared contents must be visible to the native accessibility tree")
        let result = model.result!
        let sourceTexts = [left.text, right.text]
        let undoBefore = [split.leftRows.undoManager?.canUndo, split.rightRows.undoManager?.canUndo]
        state.settings.tabWidth = 4
        split.update()
        let tabAtFour = (split.leftRows.typingAttributes[.paragraphStyle] as! NSParagraphStyle).defaultTabInterval
        state.settings.tabWidth = 8
        split.update()
        for rows in [split.leftRows, split.rightRows] {
            let typing = rows.typingAttributes[.paragraphStyle] as! NSParagraphStyle
            let storage = rows.textStorage!.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
            precondition(abs(typing.defaultTabInterval - 2 * tabAtFour) < 0.01, "4→8 updates typing paragraph immediately")
            precondition(abs(storage.defaultTabInterval - 2 * tabAtFour) < 0.01, "4→8 updates storage paragraph immediately")
            precondition(!rows.usesFontPanel, "comparison retains font-panel isolation")
        }
        precondition([left.text, right.text] == sourceTexts && [split.leftRows.string, split.rightRows.string] == sourceTexts, "format-only update preserves source text")
        precondition([split.leftRows.undoManager?.canUndo, split.rightRows.undoManager?.canUndo] == undoBefore, "format-only update preserves undo availability")
        state.settings.tabWidth = 4
        split.update()
        split.leftRows.selectAll(nil)
        split.rightRows.selectAll(nil)
        precondition((split.leftRows.string as NSString).substring(with: split.leftRows.selectedRange()) == left.text, "native character copy excludes alignment gaps and preserves full Unicode and CRLF")
        precondition(split.rightRows.string == right.text)
        precondition(split.leftRows.isEditable && split.rightRows.isEditable)
        // Shared source lines must have the same glyph y despite an inserted comparison row.
        for row in result.rows where row.leftLine != nil && row.rightLine != nil {
            let a = result.leftLines[row.leftLine!].range.location
            let b = result.rightLines[row.rightLine!].range.location
            let lm = split.leftRows.layoutManager!, rm = split.rightRows.layoutManager!
            lm.ensureLayout(for: split.leftRows.textContainer!)
            rm.ensureLayout(for: split.rightRows.textContainer!)
            let ly = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: a), effectiveRange: nil).minY + split.leftRows.textContainerOrigin.y
            let ry = rm.lineFragmentUsedRect(forGlyphAt: rm.glyphIndexForCharacter(at: b), effectiveRange: nil).minY + split.rightRows.textContainerOrigin.y
            precondition(abs(ly - ry) < 1, "native glyph rows must align across a gap: \(ly) vs \(ry)")
        }
        // Native Select All may reveal the selection end; restore the viewport for gutter checks.
        split.leftScroll.contentView.scroll(to: .zero)
        split.leftScroll.reflectScrolledClipView(split.leftScroll.contentView)
        settle()
        precondition(split.gutter.subviews.count == result.hunks.count * 2, "visible differences expose both native buttons")
        let rightHorizontalOrigin = split.rightScroll.contentView.bounds.minX
        split.leftScroll.contentView.scroll(to: NSPoint(x: 40, y: 600))
        settle()
        precondition(abs(split.leftScroll.contentView.bounds.minY - split.rightScroll.contentView.bounds.minY) < 1)
        precondition(abs(split.rightScroll.contentView.bounds.minX - rightHorizontalOrigin) < 1, "horizontal position is independent of the other pane: baseline \(rightHorizontalOrigin), current \(split.rightScroll.contentView.bounds.minX)")
        precondition(split.gutter.subviews.isEmpty, "offscreen differences do not allocate controls")
        model.selectHunk(0)
        model.nextDifference()
        split.update()
        precondition(split.leftScroll.contentView.bounds.minY < 200, "navigation returns to the difference")
        // Apply two separate blocks, then route Cmd-Z through the native window responder.
        precondition(model.canMergeRight, "development fixture must permit native merge and keyboard undo checks")
        if model.canMergeRight {
            let before = right.text
            precondition(model.result!.hunks.count >= 2)
            model.applyHunk(0, direction: .leftToRight)
            waitForResult(model)
            let afterFirst = right.text
            precondition(afterFirst != before)
            model.selectHunk(0)
            split.update()
            guard let arrow = split.gutter.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == "→" }) else { preconditionFailure("remaining visible hunk has a native arrow") }
            arrow.performClick(nil)
            waitForResult(model)
            precondition(right.text != afterFirst, "native arrow dispatches into the source document")
            window.makeFirstResponder(split.rightRows)
            let undoEvent = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: 6)!
            window.sendEvent(undoEvent)
            precondition(right.text == afterFirst, "Cmd-Z in comparison undoes only the last merged block")
            model.undo(.right)
            precondition(right.text == before, "per-side undo reverses the first block")
            waitForResult(model)
        }
        model.swapSides()
        waitForResult(model)
        split.update()
        precondition(split.leftRows.string == right.text && split.rightRows.string == left.text)
        let savedRight = right.text
        right.text += "edited"
        waitForResult(model)
        split.update()
        precondition(split.leftRows.string == right.text, "external changes refresh the native source editor")
        right.text = savedRight
        model.swapSides()
        waitForResult(model)
        split.update()
        precondition(split.leftRows.accessibilityValue()?.isEmpty == false, "VoiceOver receives native source text")
        for language in ["zh-Hans", "en", "ja", "de"] {
            let revisionBeforeLanguageChange = model.comparisonRevision
            let selectionBeforeLanguageChange = model.selectedHunk
            state.settings.interfaceLanguage = language
            precondition(model.status == LF("共 %d 个差异区块", model.result!.hunks.count), "comparison status must follow language without recomputing")
            precondition(model.comparisonRevision == revisionBeforeLanguageChange && model.selectedHunk == selectionBeforeLanguageChange, "language switching must preserve comparison and selection")
            for appearance in ["light", "dark"] {
                state.settings.appearance = appearance
                for width in [CGFloat(440), 900] {
                    let host = NSHostingView(rootView: FileComparisonView(model: model))
                    host.sizingOptions = []
                    window.contentView = host
                    window.setContentSize(NSSize(width: width, height: 400))
                    settle()
                    host.layoutSubtreeIfNeeded()
                    precondition(host.bounds.width == width && host.bounds.height == 400)
                    assertHostedAlignment(host, model: model, context: "\(language)-\(appearance)-\(width) before render", inspectGlyphs: false)
                    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { preconditionFailure("comparison must render offscreen") }
                    host.cacheDisplay(in: host.bounds, to: rep)
                    assertHostedAlignment(host, model: model, context: "\(language)-\(appearance)-\(width) after render")
                    let folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MACPAD_TEST_ROOT"]!)
                    try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("compare-\(language)-\(appearance)-\(Int(width)).png"))
                }
            }
        }
        // Leading, trailing, and wholly empty sides retain source-only text and aligned glyphs.
        let inserted = (0..<30).map { "inserted \($0)" }.joined(separator: "\n")
        for (lhs, rhs) in [("tail", inserted + "\ntail"), ("head", "head\n" + inserted), ("", "one\ntwo"), ("", "")] {
            left.text = lhs; right.text = rhs
            waitForResult(model); split.update()
            let fixture = model.result!
            precondition(split.leftRows.string == lhs && split.rightRows.string == rhs)
            for (editor, lines, side) in [(split.leftRows, fixture.leftLines, FileComparisonSide.left), (split.rightRows, fixture.rightLines, FileComparisonSide.right)] {
                let manager = editor.layoutManager!
                manager.ensureLayout(for: editor.textContainer!)
                for (rowIndex, row) in fixture.rows.enumerated() {
                    guard let line = side == .left ? row.leftLine : row.rightLine else { continue }
                    let glyph = manager.glyphIndexForCharacter(at: lines[line].range.location)
                    let y = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).minY + editor.textContainerOrigin.y
                    let expected = ComparisonRowsView.baseInset + CGFloat(rowIndex) * split.rowHeight
                    precondition(abs(y - expected) < 1, "first/last native glyph row aligns at \(expected), got \(y)")
                    precondition(abs((editor.ruler?.labelY(forLine: line) ?? -1000) - y) < 1, "ruler uses glyph row, excluding before-space")
                }
                let requiredHeight = CGFloat(fixture.rows.count) * split.rowHeight + 2 * ComparisonRowsView.baseInset
                precondition(editor.frame.height >= requiredHeight, "empty/trailing aligned height side=\(side) actual=\(editor.frame.height) required=\(requiredHeight) min=\(editor.minSize.height) max=\(editor.maxSize.height) clip=\(editor.enclosingScrollView?.contentSize.height ?? -1) extra=\(manager.extraLineFragmentRect)")
                if editor.string.isEmpty {
                    precondition(editor.ruler?.starts == [0], "empty native editor retains its first caret line")
                    precondition(editor.ruler?.labelY(forLine: 0) != nil)
                }
            }
            precondition(abs(split.leftRows.frame.height - split.rightRows.frame.height) < 1, "both native documents retain the same aligned scroll height")
            if lhs == "tail" {
                let firstY = split.leftRows.ruler!.labelY(forLine: 0)!
                split.leftScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, firstY - 40)))
                settle()
                precondition(split.leftRows.ruler!.visibleLineNumbers().contains(1), "leading gap must not hide the first visible ruler label")
            }
        }
        left.text = "a"
        right.text = "a\n"
        waitForResult(model)
        split.update()
        split.leftRows.selectAll(nil)
        split.rightRows.selectAll(nil)
        precondition(split.leftRows.string == "a")
        precondition(split.rightRows.string == "a\n")
        let controller = FileComparisonWindowController.shared
        controller.present(state: state, settings: state.settings)
        let comparisonHost = controller.window!.contentView as! NSHostingView<FileComparisonView>
        let presentedModel = comparisonHost.rootView.model
        precondition(presentedModel.leftID == nil && presentedModel.rightID == nil, "new comparison window starts with no selected sources")
        settle()
        func findComparison(_ view: NSView) -> ComparisonSplitView? {
            if let split = view as? ComparisonSplitView { return split }
            return view.subviews.lazy.compactMap { findComparison($0) }.first
        }
        let emptySplit = findComparison(comparisonHost)!
        precondition(!emptySplit.leftRows.isEditable && !emptySplit.rightRows.isEditable && emptySplit.leftRows.string.isEmpty && emptySplit.rightRows.string.isEmpty, "unselected panes must not edit or display another tab")
        presentedModel.leftID = left.id
        presentedModel.rightID = right.id
        controller.present(state: state, settings: state.settings)
        precondition(presentedModel.leftID == left.id && presentedModel.rightID == right.id, "raising the same window preserves explicit manual choices")
        controller.window?.close()
        precondition(controller.window == nil, "closing releases the comparison host and retained model")
        controller.present(state: state, settings: state.settings)
        let reopened = (controller.window!.contentView as! NSHostingView<FileComparisonView>).rootView.model
        precondition(reopened.leftID == nil && reopened.rightID == nil, "closing and reopening does not preselect the previous sources")
        controller.window?.close()
        // Paragraph changes must preserve an existing source edit's undo record.
        for (document, text) in [(left, "a\tb\nline"), (right, "a\tc\nline")] {
            let surface = state.surface(for: document)
            precondition(surface.replace(NSRange(location: 0, length: surface.textView.string.utf16.count), with: text))
        }
        window.contentView = split
        split.layoutSubtreeIfNeeded()
        waitForResult(model); split.update()
        precondition(window.makeFirstResponder(split.leftRows))
        let beforeNativeEdit = left.text
        split.leftRows.insertText("EDIT", replacementRange: NSRange(location: 0, length: 0))
        waitForResult(model); split.update()
        precondition(left.text == "EDIT" + beforeNativeEdit)
        state.settings.tabWidth = 8
        split.update()
        precondition(left.text == "EDIT" + beforeNativeEdit, "tab preference preserves source edit")
        split.leftRows.undo(nil)
        precondition(left.text == beforeNativeEdit, "tab preference preserves the existing source undo record")
        state.settings.tabWidth = 4
        waitForResult(model); split.update()
        // Report the cost of exact preceding-row layout at a representative bounded size.
        let boundedText = String(repeating: "comparison bounded line content 01234567890123456789\n", count: 20_000)
        left.text = boundedText; right.text = "changed\n" + boundedText
        waitForResult(model)
        let started = ProcessInfo.processInfo.systemUptime
        let boundedSplit = ComparisonSplitView(model: model)
        let created = ProcessInfo.processInfo.systemUptime
        boundedSplit.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
        boundedSplit.layoutSubtreeIfNeeded()
        let framed = ProcessInfo.processInfo.systemUptime
        boundedSplit.leftRows.layoutManager!.ensureLayout(for: boundedSplit.leftRows.textContainer!)
        let leftLaidOut = ProcessInfo.processInfo.systemUptime
        boundedSplit.rightRows.layoutManager!.ensureLayout(for: boundedSplit.rightRows.textContainer!)
        let rightLaidOut = ProcessInfo.processInfo.systemUptime
        print("Comparison layout: 20,000 lines, \(boundedText.utf8.count) bytes/side, init=\(created - started)s frame=\(framed - created)s ensureLeft=\(leftLaidOut - framed)s ensureRight=\(rightLaidOut - leftLaidOut)s total=\(rightLaidOut - started)s resizePasses=\(boundedSplit.documentResizePassCount) constraintUpdates=\(boundedSplit.documentConstraintUpdateCount) frameUpdates=\(boundedSplit.documentFrameUpdateCount)")
        model.stop()
        window.close()
        try verifyDifferenceColors()
        print("PASS comparison native editable character selection, full Unicode lines, gap glyph alignment, synchronized scrolling, independent horizontal positions, virtual arrows, navigation, block application and narrow multilingual appearance rendering")
    }
    @MainActor static func verifyDifferenceColors() throws {
        let root = MacPadEnvironment.testRoot!
        let state = AppState(sessionDirectory: root.appendingPathComponent("color-rendering"))
        state.settings.interfaceLanguage = "zh-Hans"
        let left = state.active!
        left.text = "{\n    \"same\": true,\n    \"RankScore\": \"model_v6_4\",\n    \"timeout\": 400,\n    \"removed\": \"legacy\",\n    \"separator\": true,\n    \"mode\": false,\n    \"footer\": 1\n}"
        state.newDocument()
        let right = state.active!
        right.text = "{\n    \"same\": true,\n    \"RankScore\": \"model_v7\",\n    \"timeout\": 400,\n    \"separator\": true,\n    \"mode\": true,\n    \"added\": \"new\",\n    \"footer\": 1\n}"
        let model = FileComparisonModel(state: state, settings: state.settings)
        model.leftID = left.id; model.rightID = right.id
        waitForResult(model)
        let host = NSHostingView(rootView: FileComparisonView(model: model))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 520), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { model.stop(); window.close() }
        func findSplit(_ view: NSView) -> ComparisonSplitView? {
            if let split = view as? ComparisonSplitView { return split }
            return view.subviews.lazy.compactMap { findSplit($0) }.first
        }
        let texts = [left.text, right.text]
        let revision = model.comparisonRevision
        for (name, hex) in [("black", "#000000"), ("dark", "#1E1E1E"), ("light", "#FFFFFF"), ("mint", "#DDF4EE")] {
            state.settings.theme.editor.backgroundHex = hex
            settle(0.15)
            host.layoutSubtreeIfNeeded()
            guard let split = findSplit(host) else { preconditionFailure("comparison split must remain hosted") }
            split.update()
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let destination = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/comparison-colors-\(name).png")
            try bitmap.representation(using: .png, properties: [:])!.write(to: destination)
            for (side, view) in [(FileComparisonSide.left, split.leftRows), (.right, split.rightRows)] {
                let palette = ComparisonDifferencePalette(background: view.backgroundColor, foreground: view.textColor!)
                let row = model.result!.rows.first { $0.kind == .changed && $0.leftLine != nil && $0.rightLine != nil }!
                let lines = side == .left ? model.result!.leftLines : model.result!.rightLines
                let line = lines[(side == .left ? row.leftLine : row.rightLine)!]
                let span = (side == .left ? row.leftHighlights : row.rightHighlights).first!
                let actual = view.layoutManager!.temporaryAttribute(.backgroundColor, atCharacterIndex: line.contentRange.location + span.location, effectiveRange: nil) as? NSColor
                precondition(actual == palette.inlineColor(for: side), "native inline spans must render the side-specific theme color")
                precondition(view.undoManager?.canUndo != true, "recoloring must not create undo entries")
            }
            precondition([left.text, right.text] == texts && revision == model.comparisonRevision, "theme changes preserve source text and settled diff ranges")
        }
        print("PASS rendered left/right diff colors on black, dark, light and mint backgrounds with preserved text, undo and ranges")
    }

}
