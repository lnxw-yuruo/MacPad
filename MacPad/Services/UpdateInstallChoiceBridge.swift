import Foundation

/// Cancellation here aborts this installation; it must never persist a version skip.
enum UpdateInstallChoice { case install, dismiss, cancel }
enum UpdateInstallPhase { case readyToRelaunch, resumedInstallation }

@MainActor final class UpdateInstallChoiceBridge {
    private let preparation: UpdateInstallPreparation
    init(preparation: UpdateInstallPreparation) { self.preparation = preparation }
    func respond(to choice: UpdateInstallChoice, phase: UpdateInstallPhase = .readyToRelaunch, reply: @escaping (UpdateInstallChoice) -> Void) {
        guard choice == .install else {
            preparation.cancel()
            reply(choice)
            return
        }
        preparation.request { success in
            // The resumed found callback persists a version skip, whereas the
            // ready callback's cancel only aborts this installation. Postpone a
            // resumed attempt; every later actual quit still saves the session.
            reply(success ? .install : (phase == .resumedInstallation ? .dismiss : .cancel))
        }
    }
}
