import AppKit

actor OpenDeliveryGate {
    var entered = false
    private var pending: CheckedContinuation<Void, Never>?
    func hold() async { entered = true; await withCheckedContinuation { pending = $0 } }
    func release() { pending?.resume(); pending = nil }
}
@main struct OpenOwnershipSmoke {
    @MainActor static func wait(_ label: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<1500 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        fatalError("Timeout: \(label)")
    }
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let root = MacPadEnvironment.testRoot!
        let state = AppState(sessionDirectory: root.appendingPathComponent("session"))
        let firstDraft = state.active!
        state.newDocument()
        let secondDraft = state.active!
        let file = root.appendingPathComponent("opened.txt")
        try Data("loaded".utf8).write(to: file)
        state.open(file)
        state.selectedID = firstDraft.id
        try await wait("load") { state.documents.contains { $0.url == file } }
        precondition(state.selectedID == firstDraft.id, "late open must not steal user-selected tab")
        precondition(state.documents.contains { $0.id == secondDraft.id })
        let loadedDocument = state.documents.first { $0.url == file }!
        state.open(file, encoding: .utf8)
        loadedDocument.text = "immediate newer edit"
        try await wait("edit during access preparation") { state.error != nil }
        precondition(state.documents.contains { $0 === loadedDocument } && loadedDocument.text == "immediate newer edit")
        loadedDocument.text = "loaded"
        state.error = nil
        let reopenGate = OpenDeliveryGate()
        state.openDelivery = { _ in await reopenGate.hold() }
        state.open(file, encoding: .utf8)
        try await wait("reopen delivery") { await reopenGate.entered }
        loadedDocument.text = "newer edit"
        await reopenGate.release()
        try await wait("stale reopen feedback") { state.error != nil }
        precondition(state.documents.contains { $0 === loadedDocument } && loadedDocument.text == "newer edit",
                     "reopen must preserve identity and edits made while reading")
        state.error = nil
        let cancelledURL = root.appendingPathComponent("cancelled.txt")
        try Data("cancelled".utf8).write(to: cancelledURL)
        let cancelGate = OpenDeliveryGate()
        state.openDelivery = { _ in await cancelGate.hold() }
        state.open(cancelledURL)
        try await wait("cancelled delivery") { await cancelGate.entered }
        state.cancelPendingOpens()
        await cancelGate.release()
        try await Task.sleep(nanoseconds: 30_000_000)
        precondition(!state.documents.contains { $0.url == cancelledURL } && state.error == nil)
        // Multiple selected files still load; the last explicit request owns focus.
        let earlierURL = root.appendingPathComponent("earlier.txt")
        let latestURL = root.appendingPathComponent("latest.txt")
        try Data("earlier".utf8).write(to: earlierURL)
        try Data("latest".utf8).write(to: latestURL)
        let earlierGate = OpenDeliveryGate()
        state.openDelivery = { url in if url == earlierURL { await earlierGate.hold() } }
        state.open(earlierURL)
        state.open(latestURL)
        try await wait("multi-file last focus") { state.active?.url == latestURL }
        try await wait("earlier delivery") { await earlierGate.entered }
        await earlierGate.release()
        try await wait("earlier still loads") { state.documents.contains { $0.url == earlierURL } }
        precondition(state.active?.url == latestURL, "earlier result cannot steal latest request focus")
        print("PASS open ownership: user selection, stale reopen, cancellation, multi-file last request focus")
    }
}
