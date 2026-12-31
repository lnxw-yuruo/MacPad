import Foundation

// Localization uses isolated defaults without loading an application or a user session.
enum MacPadEnvironment { static let defaults = UserDefaults(suiteName: "macpad-large-request-tests")! }

@main struct LargeFileRequestAssertions {
    @MainActor static func wait(_ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(3)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        preconditionFailure("request must settle before watchdog")
    }
    @MainActor static func main() async throws {
        let state = LargeFileSearchRequest()
        var locations: [UInt64] = []
        state.query = "A"
        let gate = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        state.start { progress in
            started.signal()
            _ = gate.wait(timeout: .now() + 2)
            // Simulate an already queued callback/completion that ignores cancellation.
            progress(0.9)
            return .match(10..<11, 7)
        } onResult: { result in
            if case .match(_, let line) = result { locations.append(line) }
        }
        await wait { started.wait(timeout: .now()) == .success }
        state.query = "B"
        precondition(!state.searching && state.offset == 0 && state.progress == 0 && state.feedback.isEmpty)
        state.start { progress in progress(0.4); return .count(2) } onResult: { _ in }
        await wait { !state.searching }
        let feedback = state.feedback
        gate.signal()
        try? await Task.sleep(nanoseconds: 100_000_000)
        precondition(locations.isEmpty, "A may not navigate after query B")
        precondition(state.offset == 0 && state.feedback == feedback && state.progress != 0.9, "A may not overwrite B count/progress/offset")
        state.query = "old-count"
        let countGate = DispatchSemaphore(value: 0)
        let countStarted = DispatchSemaphore(value: 0)
        let countCancelled = DispatchSemaphore(value: 0)
        state.start { progress in
            countStarted.signal()
            _ = countGate.wait(timeout: .now() + 2)
            if Task.isCancelled { countCancelled.signal() }
            progress(0.8)
            return .count(999)
        } onResult: { _ in preconditionFailure("obsolete count may not publish") }
        await wait { countStarted.wait(timeout: .now()) == .success }
        state.query = "new-find"
        state.start { _ in .match(30..<31, 12) } onResult: { result in
            if case .match(_, let line) = result { locations.append(line) }
        }
        await wait { !state.searching }
        let newFeedback = state.feedback
        countGate.signal()
        await wait { countCancelled.wait(timeout: .now()) == .success }
        try? await Task.sleep(nanoseconds: 100_000_000)
        precondition(state.feedback == newFeedback && state.offset == 31 && state.progress != 0.8 && locations == [12], "obsolete count cannot overwrite a newer find")
        locations.removeAll()
        let oldRequest = state.requestID
        state.invalidate()
        precondition(!state.isCurrent(oldRequest), "cleanup invalidates pending indexed navigation")
        state.query = "C"
        state.start { _ in .match(20..<21, 9) } onResult: { result in
            if case .match(_, let line) = result { locations.append(line) }
        }
        await wait { !state.searching }
        precondition(state.offset == 21 && locations == [9], "new source/reopened viewer can search")
        state.invalidate()
        precondition(state.offset == 0 && !state.searching)
        print("PASS large-file stale progress/count/find/offset/navigation and cleanup request identity")
    }
}
