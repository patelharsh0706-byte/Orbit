import AppKit
import Combine
import Sparkle

/// Auto-updates through Sparkle. Orbit reads a small feed file (SUFeedURL in Config/Orbit-Info.plist),
/// and when it lists a newer build, Sparkle offers it, checks its signature, installs it and relaunches.
///
/// Sparkle asks on the second launch whether to check automatically; the answer is kept in
/// Orbit's defaults and shown as the switch in Settings.
@MainActor
final class Updates: NSObject, ObservableObject {
    @Published private(set) var canCheck = false
    @Published var checksAutomatically = false {
        didSet {
            if controller.updater.automaticallyChecksForUpdates != checksAutomatically {
                controller.updater.automaticallyChecksForUpdates = checksAutomatically
            }
        }
    }

    private var controller: SPUStandardUpdaterController!

    /// "0.1": what people see as Orbit's version.
    var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        checksAutomatically = controller.updater.automaticallyChecksForUpdates
        controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheck)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .removeDuplicates()
            .sink { [weak self] value in self?.checksAutomatically = value }
            .store(in: &subscriptions)
    }

    private var subscriptions = Set<AnyCancellable>()

    /// "Check for Updates…": Orbit has no Dock icon, so bring its windows forward first.
    func checkNow() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }
}

extension Updates: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        NSLog("[Orbit] update found: %@ (%@)", item.displayVersionString, item.versionString)
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        NSLog("[Orbit] no update: this is the newest version")
    }

    nonisolated func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        NSLog("[Orbit] update downloaded: build %@", item.versionString)
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        NSLog("[Orbit] installing update: build %@", item.versionString)
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        NSLog("[Orbit] update stopped: %@", error.localizedDescription)
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        NSLog("[Orbit] update check finished%@", error.map { ": \($0.localizedDescription)" } ?? "")
    }
}

extension Updates: SPUStandardUserDriverDelegate {
    // A menu bar app's update window can open behind other apps; Sparkle asks background apps to opt in
    // to its gentle reminders, and Orbit brings the window forward when it shows one.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        Task { @MainActor in NSApp.activate(ignoringOtherApps: true) }
    }
}
