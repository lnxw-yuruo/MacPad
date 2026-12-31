import Foundation

// Small protocol-only harness: does not mount SwiftUI or read application data.
@MainActor final class AppState {
    var holds = 0
    var calls = 0
    var result = true
    var delayed = false
    var pending: CheckedContinuation<Bool, Never>?
    func beginSessionClose() { holds += 1 }
    func endSessionClose() { holds -= 1 }
    func prepareTerminationAsync() async -> Bool {
        calls += 1
        if delayed { return await withCheckedContinuation { pending = $0 } }
        return result
    }
}

@main struct UpdateChoiceSmoke {
    @MainActor static func main() async {
        let owner = AppState()
        let preparation = UpdateInstallPreparation(owner: owner)
        let bridge = UpdateInstallChoiceBridge(preparation: preparation)
        var replies: [UpdateInstallChoice] = []
        bridge.respond(to: .dismiss) { replies.append($0) }
        bridge.respond(to: .cancel) { replies.append($0) }
        precondition(owner.calls == 0 && owner.holds == 0 && replies == [.dismiss, .cancel])
        owner.result = false
        bridge.respond(to: .install) { replies.append($0) }
        for _ in 0..<30 { await Task.yield() }
        precondition(replies.last == .cancel && owner.holds == 0)
        bridge.respond(to: .install, phase: .resumedInstallation) { replies.append($0) }
        for _ in 0..<30 { await Task.yield() }
        precondition(replies.last == .dismiss && owner.holds == 0, "resumed failure postpones immediate attempt without persisting a version skip")
        owner.result = true
        bridge.respond(to: .install) { replies.append($0) }
        for _ in 0..<30 { await Task.yield() }
        precondition(replies.last == .install && owner.holds == 1)
        preparation.terminationCancelled()
        precondition(owner.holds == 0)
        owner.delayed = true
        for phase in [UpdateInstallPhase.readyToRelaunch, .resumedInstallation] {
            let count = replies.count
            bridge.respond(to: .install, phase: phase) { replies.append($0) }
            for _ in 0..<1000 where owner.pending == nil { await Task.yield() }
            precondition(owner.pending != nil && owner.holds == 1)
            preparation.cancel()
            precondition(replies.count == count + 1 && replies.last == (phase == .readyToRelaunch ? .cancel : .dismiss) && owner.holds == 0)
            owner.pending!.resume(returning: true)
            owner.pending = nil
            for _ in 0..<30 { await Task.yield() }
            precondition(replies.count == count + 1, "late persistence completion must not install after cancellation")
        }
        print("PASS final/resumed choices, failure without accidental version skip, retry, cancellation and exactly-once replies")
    }
}
