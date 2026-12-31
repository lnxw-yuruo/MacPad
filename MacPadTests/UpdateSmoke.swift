import AppKit

@MainActor private final class Session: UpdateSessionPreparing {
    var holds = 0
    var calls = 0
    var result = true
    var error = false
    var continuation: CheckedContinuation<Void, Never>?
    var delayed = false
    func beginSessionClose() { holds += 1 }
    func endSessionClose() { holds -= 1 }
    func prepareUpdateSession() async throws -> Bool {
        calls += 1
        if delayed { await withCheckedContinuation { continuation = $0 } }
        if error { throw CocoaError(.fileWriteUnknown) }
        try Task.checkCancellation()
        return result
    }
}
@main struct UpdateSmoke {
    @MainActor static func main() async throws {
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        let valid: [String: Any] = ["MacPadDistributionChannel": "direct", "SUFeedURL": "https://usemacpad.com/updates/appcast.xml", "SUPublicEDKey": key]
        precondition(UpdateConfiguration(info: valid, productionDirect: true) != nil)
        precondition(UpdateConfiguration(info: valid, productionDirect: false) == nil)
        for (field, bad) in [("MacPadDistributionChannel", "app-store"), ("SUFeedURL", "http://usemacpad.com/updates/appcast.xml"), ("SUFeedURL", "https://user:pass@usemacpad.com/updates/appcast.xml"), ("SUFeedURL", "https://usemacpad.com/updates/appcast.xml?q=secret"), ("SUFeedURL", "https://evil.example/updates/appcast.xml"), ("SUPublicEDKey", "bad"), ("SUPublicEDKey", Data(repeating: 1, count: 31).base64EncodedString())] {
            var info = valid; info[field] = bad
            precondition(UpdateConfiguration(info: info, productionDirect: true) == nil, "reject \(field)")
        }
        precondition(UpdateConfiguration(info: [:], productionDirect: true) == nil)
        let session = Session()
        let preparation = UpdateInstallPreparation(owner: session)
        let choices = UpdateInstallChoiceBridge(preparation: preparation)
        var decisions: [UpdateInstallChoice] = []
        choices.respond(to: .dismiss) { decisions.append($0) }
        choices.respond(to: .cancel) { decisions.append($0) }
        precondition(decisions == [.dismiss, .cancel] && session.calls == 0 && session.holds == 0)
        session.result = false
        choices.respond(to: .install) { decisions.append($0) }
        for _ in 0..<10 { await Task.yield() }
        precondition(decisions.last == .cancel && session.holds == 0, "failed persistence cancels only this installation")
        session.result = true
        choices.respond(to: .install) { decisions.append($0) }
        for _ in 0..<10 { await Task.yield() }
        precondition(decisions.last == .install && session.holds == 1)
        preparation.cancel()
        session.calls = 0
        session.delayed = true
        var replies: [Bool] = []
        preparation.request { replies.append($0) }
        preparation.request { replies.append($0) }
        precondition(session.holds == 1 && replies.isEmpty)
        await Task.yield()
        precondition(session.calls == 1)
        session.continuation!.resume()
        for _ in 0..<10 { await Task.yield() }
        precondition(replies == [true, true] && session.holds == 1, "hold through confirmed exit")
        preparation.cancel()
        precondition(session.holds == 0)
        session.delayed = false; session.result = false
        preparation.request { replies.append($0) }
        for _ in 0..<10 { await Task.yield() }
        precondition(replies.last == false && session.holds == 0)
        session.result = true; session.error = true
        preparation.request { replies.append($0) }
        for _ in 0..<10 { await Task.yield() }
        precondition(replies.last == false && session.holds == 0)
        session.error = false; session.delayed = true
        let count = replies.count
        preparation.request { replies.append($0) }
        await Task.yield()
        preparation.cancel()
        precondition(replies.count == count + 1 && replies.last == false && session.holds == 0)
        session.continuation!.resume()
        for _ in 0..<10 { await Task.yield() }
        precondition(replies.count == count + 1, "aborted work replies once")
        session.delayed = false
        preparation.request { replies.append($0) }
        for _ in 0..<10 { await Task.yield() }
        precondition(replies.last == true && session.holds == 1, "retry after abort")
        preparation.terminationCancelled()
        precondition(session.holds == 0)
        var absent: Session? = Session()
        let missing = UpdateInstallPreparation(owner: absent!)
        absent = nil
        missing.request { precondition(!$0) }
        var abandoned: UpdateInstallPreparation? = UpdateInstallPreparation(owner: session)
        session.delayed = true
        abandoned!.request { replies.append($0) }
        await Task.yield()
        abandoned = nil
        for _ in 0..<10 { await Task.yield() }
        precondition(session.holds == 0 && replies.last == false, "owner cleanup releases hold")
        session.continuation!.resume()
        let root = MacPadEnvironment.testRoot!
        let directory = root.appendingPathComponent("update-persistence")
        var state: AppState? = AppState(sessionDirectory: directory)
        state!.settings.restoreSession = true
        let document = state!.active!
        state!.surface(for: document).replace(NSRange(location: 0, length: 0), with: "update draft 中文")
        state!.surface(for: document).textView.setSelectedRange(NSRange(location: 2, length: 3))
        let id = document.id
        let real = UpdateInstallPreparation(owner: state!)
        var persisted: Bool?
        real.request { persisted = $0 }
        precondition(state!.sessionTransition && !state!.surface(for: document).textView.isEditable)
        for _ in 0..<500 where persisted == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        precondition(persisted == true && state!.sessionTransition)
        real.terminationCancelled()
        precondition(!state!.sessionTransition)
        state = nil
        let restored = AppState(sessionDirectory: directory)
        let draft = restored.documents.first { $0.id == id }!
        precondition(draft.text == "update draft 中文")
        precondition(restored.surface(for: draft).textView.selectedRange() == NSRange(location: 2, length: 3))
        print("PASS update config, concurrent preparation, backup failure/throw, abort, retry, termination cancellation, owner loss, real draft/selection persistence")
    }
}
