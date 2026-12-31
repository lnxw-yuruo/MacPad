import AppKit

@main struct LifecycleSmoke {
    @MainActor static func verifyDraftNumbering(root: URL) async throws {
        let directory = root.appendingPathComponent("draft-numbering")
        var state: AppState? = AppState(sessionDirectory: directory)
        state!.settings.restoreSession = true
        let firstID = state!.active!.id
        state!.newDocument()
        let second = state!.active!
        state!.newDocument()
        let third = state!.active!
        third.text = "retained draft"
        third.selection = NSRange(location: 3, length: 2)
        let thirdID = third.id
        state!.close(second)
        state!.newDocument()
        precondition(state!.active!.title == "new 2", "new drafts must reuse the smallest free number")
        precondition(state!.active!.id != second.id, "reusing a name must create a new document identity")
        state!.close(state!.active!)
        state!.checkpoint()
        precondition(state!.prepareTermination())
        state = nil

        let restored = AppState(sessionDirectory: directory)
        let preserved = restored.documents.first { $0.id == thirdID }!
        precondition(preserved.title == "new 3" && preserved.text == "retained draft")
        precondition(preserved.selection == NSRange(location: 3, length: 2))
        restored.newDocument()
        precondition(restored.active!.title == "new 2", "restored gaps must remain reusable without renaming existing drafts")
        let first = restored.documents.first { $0.id == firstID }!
        let savedURL = root.appendingPathComponent("saved-numbered-draft.txt")
        try Data().write(to: savedURL)
        first.url = savedURL
        restored.newDocument()
        precondition(restored.active!.title == "new 1", "saved documents must not reserve their old draft number")
        precondition(first.title == "saved-numbered-draft.txt" && preserved.title == "new 3")
        precondition(Set(restored.documents.filter { $0.url == nil }.map(\.title)).count == restored.documents.filter { $0.url == nil }.count)

        let empty = AppState(sessionDirectory: root.appendingPathComponent("numbering-reset"))
        let old = empty.active!
        empty.newDocument()
        for document in empty.documents { empty.close(document) }
        empty.newDocument()
        precondition(empty.active!.title == "new 1", "closing all drafts must restart numbering at one")
        let newID = empty.active!.id
        empty.close(old)
        precondition(empty.active!.id == newID, "stale references must not close a new draft with a reused name")
    }
    @MainActor static func main() async throws {
        var state: AppState! = AppState()
        state.settings.restoreSession = true
        let root = MacPadEnvironment.testRoot!
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await verifyDraftNumbering(root: root)
        let file = root.appendingPathComponent("opened.txt").standardizedFileURL.resolvingSymlinksInPath()
        try Data("hello 中文\r\nsecond".utf8).write(to: file)
        state.open(file)
        state.open(file)
        for _ in 0..<100 where !state.documents.contains(where: { $0.url == file }) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let opened = state.documents.filter { $0.url == file }
        precondition(opened.count == 1, "concurrent opens deduplicate")
        let document = opened[0]
        precondition(document.text == "hello 中文\nsecond")
        precondition(document.lineEnding == .crlf)
        // A reopen request must preserve edits made while its read is in flight.
        state.open(file, encoding: .utf8)
        state.surface(for: document).replace(NSRange(location: 0, length: 0), with: "new ")
        for _ in 0..<30 { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(state.documents.contains(where: { $0 === document }))
        precondition(document.text.hasPrefix("new "))
        precondition(state.error != nil)
        state.error = nil
        let didSave = await state.save(document)
        precondition(didSave)
        precondition(!document.isDirty)
        let saved = try String(contentsOf: file, encoding: .utf8)
        precondition(saved == "new hello 中文\r\nsecond")
        document.encoding = .utf16BE
        document.lineEnding = .cr
        document.hasBOM = true
        document.selection = NSRange(location: 4, length: 3)
        state.checkpoint()
        let documentID = document.id
        precondition(state.prepareTermination(), "normal quit retains unsaved draft")
        state = nil
        let restored = AppState()
        let draft = restored.documents.first { $0.id == documentID }!
        precondition(draft.isDirty, "format-only unsaved state restored")
        precondition(draft.encoding == .utf16BE && draft.savedEncoding == .utf8)
        precondition(restored.surface(for: draft).textView.selectedRange() == NSRange(location: 4, length: 3))
        for _ in 0..<30 { restored.newDocument() }
        for (index, item) in restored.documents.enumerated() {
            let surface = restored.surface(for: item)
            surface.replace(NSRange(location: 0, length: (item.text as NSString).length), with: "document \(index)")
        }
        for (index, item) in restored.documents.enumerated() { precondition(item.text == "document \(index)") }
        let emptyStore = root.appendingPathComponent("closed-last-tab")
        var lastTabState: AppState? = AppState(sessionDirectory: emptyStore)
        let lastTab = lastTabState!.active!
        lastTabState!.close(lastTab)
        precondition(lastTabState!.documents.isEmpty && lastTabState!.selectedID == nil, "closing the last tab must leave an empty workspace")
        lastTabState!.close(lastTab)
        precondition(lastTabState!.documents.isEmpty, "repeated stale close must not create tabs")
        precondition(lastTabState!.prepareTermination())
        lastTabState = nil
        let emptyRestored = AppState(sessionDirectory: emptyStore)
        precondition(emptyRestored.documents.isEmpty && emptyRestored.active == nil, "restart preserves an intentionally empty workspace")
        emptyRestored.newDocument()
        let createdID = emptyRestored.active!.id
        emptyRestored.close(lastTab)
        precondition(emptyRestored.documents.count == 1 && emptyRestored.active!.id == createdID, "stale close cannot affect a newly created tab")
        print("PASS lifecycle files, recovery, 30+ tabs, last-tab close, empty-session restart and explicit new")
    }
}
