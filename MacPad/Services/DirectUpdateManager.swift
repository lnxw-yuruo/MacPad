import AppKit
import Combine
#if MACPAD_DIRECT || MACPAD_UPDATE_QA
import Sparkle
#endif

/// One updater per application, started only after the first editing session mounts.
@MainActor final class DirectUpdateManager: NSObject, ObservableObject {
    @Published private(set) var available = false
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = false
    private var started = false
    private var preparation: UpdateInstallPreparation?
#if MACPAD_DIRECT || MACPAD_UPDATE_QA
    private var configuration: UpdateConfiguration?
    private var updater: SPUUpdater?
    private var driver: PreparedUpdateUserDriver?
    private var observations: [NSKeyValueObservation] = []
#endif
    func startOnce(state: AppState) {
        guard !started else { return }
        started = true
#if MACPAD_DIRECT || MACPAD_UPDATE_QA
#if MACPAD_UPDATE_QA
        let validated = UpdateConfiguration.updateQA(info: Bundle.main.infoDictionary ?? [:])
#else
        let validated = UpdateConfiguration(info: Bundle.main.infoDictionary ?? [:], productionDirect: UpdateConfiguration.productionDirect)
#endif
        guard let validated else { return }
        configuration = validated
        let preparation = UpdateInstallPreparation(owner: state)
        self.preparation = preparation
        let driver = PreparedUpdateUserDriver(preparation: preparation)
        self.driver = driver
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        self.updater = updater
        // Profile opt-ins from old installs must not add system data to requests.
        updater.sendsSystemProfile = false
        do {
            try updater.start()
            available = true
            observations = [
                updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                    Task { @MainActor [weak self] in self?.canCheckForUpdates = updater.canCheckForUpdates }
                },
                updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                    Task { @MainActor [weak self] in self?.automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates }
                }
            ]
        } catch {
            self.updater = nil
            self.driver = nil
            self.preparation = nil
        }
#endif
    }
    func checkForUpdates() {
#if MACPAD_DIRECT || MACPAD_UPDATE_QA
        guard available, canCheckForUpdates else { return }
        updater?.checkForUpdates()
#endif
    }
    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
#if MACPAD_DIRECT || MACPAD_UPDATE_QA
        guard available, let updater, updater.automaticallyChecksForUpdates != enabled else { return }
        updater.automaticallyChecksForUpdates = enabled
#endif
    }
    func terminationBegan() { preparation?.terminationBegan() }
    func terminationCancelled() { preparation?.terminationCancelled() }
}

#if MACPAD_DIRECT || MACPAD_UPDATE_QA
extension DirectUpdateManager: SPUUpdaterDelegate {
    func feedURLString(for updater: SPUUpdater) -> String? { configuration?.feedURL.absoluteString }
    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? { [] }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) { preparation?.cancel() }
}

/// Preserve Sparkle's complete native UI and localizations, interposing only the
/// final installation decision. A download choice must never freeze the editor.
@MainActor private final class PreparedUpdateUserDriver: NSObject, SPUUserDriver {
    private let standard = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
    private let preparation: UpdateInstallPreparation
    private let choices: UpdateInstallChoiceBridge
    init(preparation: UpdateInstallPreparation) {
        self.preparation = preparation
        choices = UpdateInstallChoiceBridge(preparation: preparation)
    }
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }
    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }
    func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        standard.showUpdateFound(with: appcastItem, state: state) { [weak self] choice in
            guard state.stage == .installing, choice == .install else { reply(choice); return }
            guard let self else { reply(.dismiss); return }
            self.choices.respond(to: .install, phase: .resumedInstallation) { result in
                // A failure must not create a persistent skipped version. The
                // SDK may keep this prepared update for a later normal quit,
                // which always passes AppDelegate's durable-session gate.
                reply(result == .install ? .install : .dismiss)
            }
        }
    }
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) { standard.showUpdateReleaseNotes(with: downloadData) }
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) { standard.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
    }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        preparation.cancel()
        standard.showUpdaterError(error, acknowledgement: acknowledgement)
    }
    func showDownloadInitiated(cancellation: @escaping () -> Void) { standard.showDownloadInitiated(cancellation: cancellation) }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) { standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength) }
    func showDownloadDidReceiveData(ofLength length: UInt64) { standard.showDownloadDidReceiveData(ofLength: length) }
    func showDownloadDidStartExtractingUpdate() { standard.showDownloadDidStartExtractingUpdate() }
    func showExtractionReceivedProgress(_ progress: Double) { standard.showExtractionReceivedProgress(progress) }
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        standard.showReady(toInstallAndRelaunch: { [weak self] choice in
            guard let self else { reply(.skip); return }
            let decision: UpdateInstallChoice = choice == .install ? .install : (choice == .dismiss ? .dismiss : .cancel)
            // AppState reports actual persistence failures. Cancellation also uses
            // false, so do not open a failure modal during a quit or driver abort.
            self.choices.respond(to: decision) { result in
                reply(result == .install ? .install : (result == .dismiss ? .dismiss : .skip))
            }
        })
    }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        standard.showInstallingUpdate(withApplicationTerminated: applicationTerminated) { [weak self] in
            self?.preparation.request { if $0 { retryTerminatingApplication() } }
        }
    }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
    }
    func dismissUpdateInstallation() {
        preparation.cancel()
        standard.dismissUpdateInstallation()
    }
    func showUpdateInFocus() { standard.showUpdateInFocus() }
}
#endif
