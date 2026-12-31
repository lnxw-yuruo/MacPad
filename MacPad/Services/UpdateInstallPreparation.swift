import Foundation

@MainActor protocol UpdateSessionPreparing: AnyObject {
    func beginSessionClose()
    func endSessionClose()
    func prepareUpdateSession() async throws -> Bool
}
extension AppState: UpdateSessionPreparing {
    func prepareUpdateSession() async throws -> Bool { await prepareTerminationAsync() }
}

/// Owns exactly one editing freeze across snapshot, persistence and the eventual quit.
/// Each request gets exactly one reply, including cancellation and abandoned drivers.
@MainActor final class UpdateInstallPreparation {
    private weak var owner: (any UpdateSessionPreparing)?
    private var work: Task<Void, Never>?
    private var generation: UUID?
    private var replies: [(Bool) -> Void] = []
    private var holding = false
    private(set) var prepared = false
    init(owner: any UpdateSessionPreparing) {
        self.owner = owner
    }
    func request(_ reply: @escaping (Bool) -> Void) {
        guard let owner else { cancel(); reply(false); return }
        if prepared { reply(true); return }
        replies.append(reply)
        guard generation == nil else { return }
        let id = UUID()
        generation = id
        holding = true
        owner.beginSessionClose()
        work = Task { [weak self, weak owner] in
            let success: Bool
            do { success = try await owner?.prepareUpdateSession() == true && !Task.isCancelled }
            catch { success = false }
            guard let self, self.generation == id else { return }
            self.finish(success)
        }
    }
    private func finish(_ success: Bool) {
        generation = nil
        work = nil
        prepared = success
        if !success { releaseHold() }
        let callbacks = replies; replies.removeAll()
        callbacks.forEach { $0(success) }
    }
    private func releaseHold() {
        if holding { holding = false; owner?.endSessionClose() }
    }
    func cancel() {
        work?.cancel(); work = nil
        finish(false)
    }
    func terminationCancelled() { cancel() }
    /// A separate quit must not race a pending installation snapshot.
    func terminationBegan() { if !prepared { cancel() } }
    deinit {
        work?.cancel()
        let owner = owner, holding = holding, callbacks = replies
        Task { @MainActor in
            if holding { owner?.endSessionClose() }
            callbacks.forEach { $0(false) }
        }
    }
}
