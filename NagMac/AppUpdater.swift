import Foundation
import Observation
import Sparkle

/// Checks for a newer Nag every few hours, downloads it in the background and leaves it ready to install.
///
/// Sparkle does the work. It reads the appcast that Deploy publishes, checks the download's EdDSA
/// signature against the public key in Info.plist, and replaces the app. Updates are never installed
/// without the user: Nag tells them one is ready and they restart when it suits them (or Sparkle
/// installs it the next time Nag quits). Restarting is held back while a strict lock is on, since that
/// lock is what stops Nag from quitting.
@MainActor
@Observable
final class AppUpdater {
    enum Phase: Equatable {
        /// Development builds and UI tests never update themselves.
        case unavailable
        case idle
        case checking
        case upToDate
        case ready(version: String)
        case failed(String)
    }

    private(set) var phase: Phase = .unavailable
    private(set) var lastChecked: Date?
    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            refresh()
        }
    }
    /// Set by the app: whether Nag can quit and relaunch right now.
    @ObservationIgnored var canRelaunch: () -> Bool = { true }

    let version: String
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var delegate: Delegate?
    @ObservationIgnored private var installNow: (() -> Void)?
    @ObservationIgnored private var userAsked = false

    var canCheck: Bool { controller?.updater.canCheckForUpdates ?? false }
    var isReady: Bool { if case .ready = phase { true } else { false } }

    init(version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0") {
        self.version = version
    }

    /// Starts Sparkle's schedule. Does nothing in debug builds, so running from Xcode never replaces itself.
    func start() {
        #if !DEBUG
        guard controller == nil else { return }
        let delegate = Delegate(owner: self)
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
        self.delegate = delegate
        self.controller = controller
        phase = .idle
        refresh()
        #endif
    }

    func checkNow() {
        guard let controller, controller.updater.canCheckForUpdates else { return }
        userAsked = true
        phase = .checking
        controller.checkForUpdates(nil)
    }

    /// Installs the downloaded update and relaunches. Returns false if a strict lock stops Nag from quitting.
    @discardableResult
    func restartToUpdate() -> Bool {
        guard let installNow, canRelaunch() else { return false }
        installNow()
        return true
    }

    fileprivate func refresh() {
        lastChecked = controller?.updater.lastUpdateCheckDate
    }

    fileprivate func readyToInstall(version: String, install: @escaping () -> Void) {
        installNow = install
        phase = .ready(version: version)
        refresh()
    }

    fileprivate func finishedCheck(_ outcome: Phase) {
        // Not having a connection is routine for a laptop, so a scheduled check that fails stays quiet.
        let shown: Phase = if case .failed = outcome, !userAsked { .idle } else { outcome }
        // A later scheduled check that finds nothing newer must not replace "ready".
        if !isReady { phase = shown }
        refresh()
    }

    fileprivate func finishedCycle() {
        userAsked = false
        if phase == .checking { phase = .idle }
        refresh()
    }

    /// Sparkle calls its delegate on the main thread.
    private final class Delegate: NSObject, SPUUpdaterDelegate {
        private unowned let owner: AppUpdater

        init(owner: AppUpdater) { self.owner = owner }

        func updater(
            _ updater: SPUUpdater,
            willInstallUpdateOnQuit item: SUAppcastItem,
            immediateInstallationBlock: @escaping () -> Void
        ) -> Bool {
            owner.readyToInstall(version: item.displayVersionString, install: immediateInstallationBlock)
            return true
        }

        func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
            owner.finishedCheck(.upToDate)
        }

        func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
            owner.finishedCheck((error as NSError).code == Int(SUError.noUpdateError.rawValue) ? .upToDate : .failed(error.localizedDescription))
        }

        func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
            owner.finishedCycle()
        }
    }
}
