import AppKit
import Observation
import Sparkle

/// Finds, downloads and installs new versions. A menu bar app is rarely quit, so a downloaded version goes in while nobody is using the Mac.
@Observable
final class Updater: NSObject, SPUUpdaterDelegate {
    static let shared = Updater()

    /// Set while a new version is downloaded and waits for a restart.
    private(set) var waitingVersion: String?
    var isAutomatic = false {
        didSet {
            guard isAutomatic != oldValue else { return }
            controller?.updater.automaticallyChecksForUpdates = isAutomatic
            controller?.updater.automaticallyDownloadsUpdates = isAutomatic
        }
    }

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var install: (() -> Void)?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// Whether a restart would interrupt a request or a download, or lose a result or something typed.
    @ObservationIgnored var isBusy: () -> Bool = { false }
    /// Whether a restart would close a window, which can wait, but not for days.
    @ObservationIgnored var hasWindow: () -> Bool = { false }

    #if DEBUG
    private static let idleTime = ProcessInfo.processInfo.environment["M8WRITE_IDLE"].flatMap(Double.init) ?? 120
    #else
    private static let idleTime = 120.0
    #endif

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    /// Debug builds have no feed and never update.
    var isAvailable: Bool { Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil }

    func start() {
        guard isAvailable, controller == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        isAutomatic = controller.updater.automaticallyChecksForUpdates && controller.updater.automaticallyDownloadsUpdates
    }

    func check() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    func restart() { install?() }

    func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void
    ) -> Bool {
        // Taking over stops further checks until this version is in. That happens at the first quiet moment, and at the latest when M8 Write quits.
        waitingVersion = item.displayVersionString
        install = immediateInstallationBlock
        waiting?.cancel()
        waiting = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.idleTime / 4))
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
                let limit = hasWindow() ? Self.idleTime * 15 : Self.idleTime
                if !Task.isCancelled, isAutomatic, idle > limit, !isBusy() { return restart() }
            }
        }
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        waiting?.cancel()
        waitingVersion = nil
        install = nil
    }
}
