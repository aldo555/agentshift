import AgentShiftCore
import AppKit
import Observation
import Sparkle

/// Keeps the app up to date from GitHub, with Sparkle. Only in released copies: one you build yourself has no
/// update feed in its Info.plist, so it never looks and never replaces your build.
@MainActor @Observable
final class Updates: NSObject {
    /// A new version that waits for you, because you chose to be asked first.
    private(set) var waiting: String?
    @ObservationIgnored private var controller: SPUStandardUpdaterController!
    /// Set once a new version is downloaded and checked. Calling it installs that and opens the app again.
    @ObservationIgnored private var install: (() -> Void)?
    /// Someone asked an agent for it, which counts as an OK.
    @ObservationIgnored private var wasAsked = false
    @ObservationIgnored private var isAutomatic = true

    static let reopensQuietly = "reopensQuietly"

    override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
    }

    static func ifReleased() -> Updates? { Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") == nil ? nil : Updates() }

    func start(automatic: Bool) {
        controller.startUpdater()
        setAutomatic(automatic)
    }

    func setAutomatic(_ on: Bool) {
        isAutomatic = on
        if controller.updater.automaticallyDownloadsUpdates != on { controller.updater.automaticallyDownloadsUpdates = on }
        if on, waiting != nil { waiting = nil; controller.updater.checkForUpdatesInBackground() }
    }

    /// From the menu, or for a version that waits. Sparkle shows what it finds.
    func check() {
        waiting = nil
        if let install { install(); return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    /// Shows nothing, and doesn’t wait for you to be away.
    func updateNow() {
        wasAsked = true
        guard install == nil else { return }
        controller.updater.automaticallyDownloadsUpdates = true
        controller.updater.checkForUpdatesInBackground()
    }

    /// Installs what’s ready, when nobody would notice.
    func installIfQuiet(isBusy: Bool, idle: Double) {
        guard let install, isAutomatic || wasAsked, !isBusy, !NSApp.isActive, NSApp.modalWindow == nil else { return }
        let window = NSApp.windows.contains { $0.canBecomeMain && $0.isVisible }
        guard wasAsked || !window || idle > 300 else { return }
        if !window { UserDefaults.standard.set(Date(), forKey: Self.reopensQuietly) }
        install()
    }

    /// Whether the app was in the menu bar only just before it updated. True once.
    static func reopenedQuietly() -> Bool {
        defer { UserDefaults.standard.removeObject(forKey: reopensQuietly) }
        return (UserDefaults.standard.object(forKey: reopensQuietly) as? Date).map { Date().timeIntervalSince($0) < 600 } ?? false
    }
}

extension Updates: SPUUpdaterDelegate {
    /// When you want to be asked, a daily look only notes what it found. A window that pops up by itself
    /// would interrupt you, or whatever agents are doing on the screen.
    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate update: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard updateCheck == .updatesInBackground, !isAutomatic, !wasAsked else { return }
        waiting = update.displayVersionString
        throw AgentShiftError("Waiting for an OK.")
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void) -> Bool {
        install = immediateInstallationBlock
        waiting = nil
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor check: SPUUpdateCheck, error: (any Error)?) {
        // Back to what you chose, if an agent's request changed it.
        if install == nil { wasAsked = false }
        if updater.automaticallyDownloadsUpdates != isAutomatic { updater.automaticallyDownloadsUpdates = isAutomatic }
    }
}

extension Updates: @preconcurrency SPUStandardUserDriverDelegate {
    /// For an update that can't install by itself, such as one that needs an administrator password.
    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool { false }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate { waiting = update.displayVersionString }
    }
    func standardUserDriverWillFinishUpdateSession() { waiting = nil }
}
