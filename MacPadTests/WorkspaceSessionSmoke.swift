import Foundation

@main struct WorkspaceSessionSmoke {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macpad-workspace-session-\(UUID().uuidString)")
        var writer: SessionJournal? = try SessionJournal(directory: folder)
        let state = WorkspaceSnapshot(rootURL: folder.appendingPathComponent("project"), expandedPaths: ["src", "src/main"], sidebarVisible: true)
        try writer!.setWorkspace(state)
        writer = nil
        writer = try SessionJournal(directory: folder)
        precondition(writer!.snapshot.workspace == state, "workspace-only edits survive WAL recovery")
        try writer!.checkpoint()
        writer = nil
        writer = try SessionJournal(directory: folder)
        precondition(writer!.snapshot.workspace == state, "workspace survives checkpoint")
        try writer!.reconcile(SessionSnapshot(documents: [], selectedID: nil))
        precondition(writer!.snapshot.workspace == state, "membership updates preserve workspace")
        try writer!.setWorkspace(nil)
        writer = nil
        writer = try SessionJournal(directory: folder)
        precondition(writer!.snapshot.workspace == nil, "closing workspace persists")
        var unicodeDocument = DocumentSnapshot(id: UUID(), url: nil, text: "café", savedText: nil, encoding: .utf8, lineEnding: .lf, hasBOM: false, selectionLocation: 0, selectionLength: 0, scrollOffset: 0)
        try writer!.upsert(unicodeDocument)
        unicodeDocument.text = "cafe\u{301}!"
        try writer!.edit(unicodeDocument, previousText: "cafe\u{301}")
        precondition(writer!.snapshot.documents.last!.text.utf8.elementsEqual(unicodeDocument.text.utf8), "older canonical-equivalent baselines require a safe full upsert")
        let legacy = Data("{\"documents\":[]}".utf8)
        let oldSnapshot = try JSONDecoder().decode(SessionSnapshot.self, from: legacy)
        precondition(oldSnapshot.workspace == nil)
        print("PASS workspace journal-only recovery, checkpoint, membership, clear and legacy snapshot")
    }
}
