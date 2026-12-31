import XCTest
import SwiftUI
@testable import MacPad

final class EditorContractTests: XCTestCase {
    @MainActor func testDuplicateSceneCannotDetachTheActiveEditor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = AppState(sessionDirectory: directory)
        let previousDelegate = AppDelegate.current
        let delegate = AppDelegate()
        defer { AppDelegate.current = previousDelegate }
        let document = try XCTUnwrap(state.active)
        document.text = "Editor contents"

        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: MainEditorScene(state: state, settings: state.settings))
            window.contentView?.layoutSubtreeIfNeeded()
            return window
        }
        let first = makeWindow()
        defer { first.close() }
        for _ in 0..<50 where document.surface?.textView.window !== first {
            first.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(document.surface?.textView.window === first)

        let duplicate = makeWindow()
        defer { duplicate.close() }
        for _ in 0..<20 {
            duplicate.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(AppDelegate.current === delegate)
        XCTAssertTrue(document.surface?.textView.window === first)
        XCTAssertEqual(document.surface?.textView.string, "Editor contents")
    }

    @MainActor func testIndependentDocumentsAndUndo() {
        let first = EditorDocument()
        let second = EditorDocument()
        let firstEditor = EditorSurface(document: first, settings: EditorSettings())
        let secondEditor = EditorSurface(document: second, settings: EditorSettings())
        firstEditor.replace(NSRange(location: 0, length: 0), with: "中文 👩🏽‍💻\nsecond")
        XCTAssertTrue(first.isDirty)
        XCTAssertEqual(second.text, "")
        firstEditor.textView.undoManager?.undo()
        XCTAssertEqual(first.text, "")
        XCTAssertEqual(secondEditor.textView.string, "")
    }

    @MainActor func testLineOperationsUseSelectionOrEntireActiveDocument() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let state = AppState(sessionDirectory: directory)
        let other = try XCTUnwrap(state.active)
        state.surface(for: other).textView.insertText("other edit\n\n", replacementRange: NSRange(location: 0, length: 0))
        state.newDocument()
        let document = try XCTUnwrap(state.active)
        let editor = state.surface(for: document)
        let original = "z\r\n\r\nb\r\na\r\nb\r\n\r\nz\r\n"
        XCTAssertTrue(editor.replace(NSRange(location: 0, length: 0), with: original))
        let undo = try XCTUnwrap(editor.textView.undoManager)
        undo.removeAllActions()

        editor.select(NSRange(location: (original as NSString).length, length: 0))
        state.lineOperation(.removeBlank)
        XCTAssertEqual(document.text, "z\r\nb\r\na\r\nb\r\nz\r\n")
        XCTAssertEqual(editor.textView.selectedRange().length, 0)
        state.lineOperation(.removeDuplicates)
        XCTAssertEqual(document.text, "z\r\nb\r\na\r\n")
        state.lineOperation(.sortAscending)
        XCTAssertEqual(document.text, "a\r\nb\r\nz\r\n")
        XCTAssertEqual(other.text, "other edit\n\n")

        let scoped = "z\nbeta\na\nbeta\n\nz"
        XCTAssertTrue(editor.replace(NSRange(location: 0, length: (document.text as NSString).length), with: scoped))
        undo.removeAllActions()
        editor.select(NSRange(location: 3, length: 5))
        state.lineOperation(.sortAscending)
        XCTAssertEqual(document.text, "z\na\nbeta\nbeta\n\nz", "a partial selection includes both touched lines")
        undo.undo()
        XCTAssertEqual(document.text, scoped)
        editor.select(NSRange(location: 2, length: 12))
        state.lineOperation(.removeDuplicates)
        XCTAssertEqual(document.text, "z\nbeta\na\n\nz")
        editor.select(NSRange(location: 1, length: 0))
        state.lineOperation(.join)
        XCTAssertEqual(document.text, "z beta a  z")
    }

    @MainActor func testSwitchingSurfacePreservesSelection() {
        let document = EditorDocument()
        let editor = EditorSurface(document: document, settings: EditorSettings())
        editor.replace(NSRange(location: 0, length: 0), with: "abc\n中文")
        editor.textView.setSelectedRange(NSRange(location: 2, length: 1))
        editor.apply(EditorSettings())
        XCTAssertEqual(editor.textView.selectedRange(), NSRange(location: 2, length: 1))
    }
}
