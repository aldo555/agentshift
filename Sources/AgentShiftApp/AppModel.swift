import AppKit
import IOKit.pwr_mgt
import AgentShiftCore
import Observation
import ServiceManagement
import SwiftUI
import UserNotifications

enum Page: String, CaseIterable, Identifiable {
    case shift = "Shift", cleanup = "Clean up", setup = "Setup", slowdowns = "Slowdowns"
    var id: String { rawValue }
}

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    var page: Page = .shift { didSet { if page != oldValue { justCleaned = nil } } }
    enum SettingsTab { case general, automatic, cleanup, connect }
    var settingsTab = SettingsTab.general
    var showsActivity = false
    private(set) var isConnected = false
    private(set) var session: AgentSession? { didSet { if oldValue != nil, session == nil { autoPaused = true } } }
    private(set) var snapshot = T3Snapshot(state: .notRunning)
    private(set) var stats = MachineStats()
    /// What slows this Mac down right now, in words. Empty when nothing does.
    private(set) var strain: [String] = []
    private(set) var power = PowerState()
    private(set) var plan: [PlannedApp] = []
    private(set) var report: CleanupReport?
    private(set) var checks: [SetupCheck] = []
    private(set) var undo: [SetupUndo] = []
    private(set) var slowdowns: SlowdownReport?
    private(set) var isReadingHistory = false
    private(set) var activity: [ActivityEntry] = []
    private(set) var hasLoaded = false
    private(set) var isCheckingSetup = false
    /// Someone pressed "Check again". Setup also checks by itself, and that shouldn't flicker.
    private(set) var isRechecking = false
    private(set) var isScanning = false
    private(set) var isCleaning = false
    private(set) var isFixing = false
    private(set) var isInstalling = false
    /// How far making this Mac's own GitHub key is. It can wait minutes for someone, so the rest of the app keeps working.
    var keyStep: GitHubKey.Step?
    private var keyTask: Task<Void, Never>?
    private(set) var turnsToday = Turns.Today()
    private(set) var isSwitching = false
    /// What a long job is doing right now, such as the app being closed.
    private(set) var step = "" { didSet { if isSwitching, !oldValue.isEmpty, oldValue != step { handled.insert(oldValue) } } }
    /// The apps that already closed or reopened in the switch that's happening now.
    private(set) var handled: Set<String> = []
    /// Disk space from the last cleaning, until you go on to something else.
    private(set) var justCleaned: Int64?
    var selected: Set<String> = [] { didSet { if selected != oldValue { justCleaned = nil } } }
    var message: Message?
    var preferences: Preferences { didSet { if preferences != oldValue { preferencesChanged(from: oldValue) } } }
    private(set) var opensAtLogin = false

    struct Message: Identifiable { let id = UUID(); var title: String; var text: String }

    let paths: Paths
    let modes: ModeSwitcher
    private let sampler = MachineSampler()
    private var lastTable: ProcessTable?
    /// The one before that, so there's always a few seconds to measure over.
    private var earlierTable: ProcessTable?
    private var scanTask: Task<Void, Never>?
    private var awake: IOPMAssertionID?
    private var t3GoneSince: Date?
    private var t3Reopens: [Date] = []
    private var hasBeenIdle = false
    /// Ending a shift, from here or from a thread, is a decision. Automatic switching
    /// respects it until someone uses the Mac again.
    private var autoPaused = false
    private var warnedLowDisk = false
    private var tidier: Tidier
    private var isTidying = false
    private var pause: Task<Void, Never>?
    private var savedState: AppState?
    private var watcher: DispatchSourceFileSystemObject?
    /// Settings that came from a thread are already saved.
    private var isAdopting = false
    /// Nil in a copy you built yourself.
    let updates = Updates.ifReleased()

    init(paths: Paths = .standard) {
        self.paths = paths
        modes = ModeSwitcher(paths: paths)
        tidier = Tidier(paths: paths)
        macName = T3Code(paths: paths).macName()
        preferences = modes.preferences()
        report = CleanupScanner(paths: paths, preferences: preferences).lastReport()
        slowdowns = Slowdowns(paths: paths).last()
        activity = ActivityLog(paths: paths).recent()
        // Processor use is the change between two looks, so take the first one now.
        _ = sampler.sample()
        selected = Set(report?.safeItems.map(\.id) ?? [])
    }

    var isOnShift: Bool { session != nil }
    /// Where the switch points. It moves as soon as you flip it, before the apps have closed.
    var showsShift: Bool { target.map { $0 == .agent } ?? isOnShift }
    private(set) var macName = "This Mac"
    private var target: MacMode?
    var isBusy: Bool { isSwitching || isCleaning || isFixing }
    var toClose: [PlannedApp] { plan.filter { $0.choice == .close } }
    var toKeep: [PlannedApp] { plan.filter { $0.choice == .keep } }
    /// Apps AgentShift closed that are still closed. You may have opened some yourself since.
    var stillClosed: [ClosedApp] { session?.closed.filter { app in !plan.contains { $0.id == app.id } } ?? [] }
    /// Climbs while apps close. Goes down again when you open one of them.
    var freed: Freed { isSwitching ? freedSoFar : Freed(stillClosed, pausedPercent: session?.pausedPercent ?? 0) }
    private var freedSoFar = Freed()
    var showsFreed: Bool { showsShift && (isSwitching ? !toClose.isEmpty || freedSoFar.memory > 0 : freed.text != nil) }
    var effects: [ShiftEffect] { ShiftEffect.list(preferences, session: session, jobs: turnsToday, power: power, name: macName) }
    var toFix: [SetupCheck] { checks.filter(\.needsFixing) }
    var ignored: [SetupCheck] { checks.filter { $0.status == .attention && $0.ignored } }
    var automaticFixes: [SetupCheck] { toFix.filter(\.isAutomatic) }
    var selectedItems: [CleanupItem] { report?.items.filter { selected.contains($0.id) && $0.blocked == nil } ?? [] }

    /// Memory doesn't count, because it isn't disk space.
    var selectedBytes: Int64 { selectedItems.filter { !$0.usesMemory }.reduce(0) { $0 + $1.bytes } }
    var hasSlowdowns: Bool { (slowdowns?.waiting ?? 0) >= 60 }

    #if DEBUG
    /// For drawing sample screens.
    func leaveOut(_ paths: Set<String>) { plan.removeAll { paths.contains($0.app.path) } }
    /// As if nothing was ever scanned, checked or read.
    func empty(_ on: Bool) {
        if on { kept = (report, checks, slowdowns); (report, checks, slowdowns) = (nil, [], nil); isCheckingSetup = true; isReadingHistory = true }
        else if let kept { (report, checks, slowdowns) = kept; isCheckingSetup = false; isReadingHistory = false }
    }
    func strained(_ reasons: [String]) { strain = reasons }
    /// Everything on screen comes from `Sample`, and nothing from this Mac.
    private func showSample() {
        let t3 = T3Code.bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }.first
        (macName, session, plan, stats, strain) = (Sample.name, Sample.session, Sample.plan(t3Code: t3 ?? "/Applications/T3 Code.app"), Sample.stats, [])
        (snapshot, turnsToday, power, activity, isConnected) = (Sample.snapshot, Sample.turns, PowerState(), Sample.activity, true)
        if !hasLoaded { (report, checks, slowdowns, undo) = (Sample.cleanup, Sample.checks, Sample.slowdowns, []); selected = Set(Sample.cleanup.safeItems.map(\.id)) }
        hasLoaded = true
    }
    /// As if this much was just cleaned.
    func cleaned(_ bytes: Int64?) { justCleaned = bytes }
    @ObservationIgnored private var kept: (CleanupReport?, [SetupCheck], SlowdownReport?)?
    #endif

    // MARK: Staying up to date

    func start() {
        watchForChanges()
        updates?.start(automatic: preferences.installUpdates)
        // An agent may have turned it on while the app was closed.
        if preferences.lowDiskAlert { allowAlerts() }
        Task {
            await refresh()
            await finishEarlierSession()
            await checkSetup()
            while !Task.isCancelled {
                let seconds = NSApp.windows.contains { $0.isVisible && $0.occlusionState.contains(.visible) && $0.frame.height > 60 } ? 3 : 15
                pause = Task { try? await Task.sleep(for: .seconds(seconds)) }
                await pause?.value
                await refresh()
                await automate()
            }
        }
    }

    /// Settings and shifts are saved by replacing files in one folder, so an agent's change shows up right away.
    private func watchForChanges() {
        try? paths.ensureSupport()
        let folder = open(paths.support.path, O_EVTONLY)
        guard folder >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.pause?.cancel() } }
        source.setCancelHandler { close(folder) }
        source.resume()
        watcher = source
    }

    private func saveAppState() {
        let state = AppState(opensAtLogin: opensAtLogin)
        guard state != savedState else { return }
        Setup(paths: paths).saveAppState(state)
        savedState = state
    }

    func refresh() async {
        #if DEBUG
        if Sample.isOn { showSample(); return }
        #endif
        let paths = paths, modes = modes, sampler = sampler, previous = lastTable, mine = preferences
        let fresh = await Task.detached(priority: .utility) {
            let table = ProcessTable.current(details: true)
            var snap = T3Code(paths: paths).snapshot()
            T3Code.addUsage(&snap, table: table, previous: previous)
            if let previous { _ = try? modes.pauseBusyJobs(table, before: previous) }
            return (table, snap, sampler.sample(), await modes.plan(table: table), (try? modes.session()) ?? nil, ActivityLog(paths: paths).recent(), T3Code(paths: paths).macName(), modes.preferences())
        }.value
        earlierTable = lastTable
        lastTable = fresh.0
        snapshot = fresh.1
        stats = fresh.2
        strain = Remote.strain(stats, lowGB: preferences.lowDiskWarningGB, now: fresh.0, before: earlierTable)
        power = PowerState.current()
        if !isSwitching { plan = fresh.3.filter { $0.id != AgentShift.bundleID } }
        session = fresh.4
        if activity != fresh.5 { activity = fresh.5 }
        macName = fresh.6
        // An agent or the command may have changed something. Your own newer click wins.
        if preferences == mine, fresh.7 != mine { isAdopting = true; preferences = fresh.7; isAdopting = false }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        saveAppState()
        hasLoaded = true
        turnsToday = Turns(paths: paths).today()
        updateAwake()
    }

    private func finishEarlierSession() async {
        let action = modes.startupAction()
        guard action != .none else { return }
        if let session, abs(session.bootTime.timeIntervalSince(MachineSampler.bootTime)) > 60 {
            try? modes.noteRestart()
            // Give your own login items time to open, so nothing is opened twice.
            try? await Task.sleep(for: .seconds(20))
        }
        await change(to: action == .resumeAgentMode ? .agent : .normal, quietly: true)
        autoPaused = false // The restart ended the shift, not you.
    }

    private func updateAwake() {
        let wanted = isOnShift && preferences.keepAwake && power.canStayAwake
        if wanted, awake == nil {
            var id = IOPMAssertionID(0)
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "This Mac is on shift for agents" as CFString, &id) == kIOReturnSuccess { awake = id }
        } else if !wanted, let id = awake { IOPMAssertionRelease(id); awake = nil }
    }

    // MARK: Automatic

    private func automate() async {
        guard !isBusy else { return }
        keepT3CodeOpen()
        // Only real keyboards, mice and trackpads count, not input that agents create.
        let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        update(idle: idle)
        if idle > 60 { hasBeenIdle = true } else { autoPaused = false }
        if isOnShift {
            if preferences.autoReturn, hasBeenIdle, idle < 10 { hasBeenIdle = false; await change(to: .normal, quietly: true) }
        } else if preferences.autoAgentMode, !autoPaused, !power.onBattery, idle > Double(preferences.autoAgentModeMinutes) * 60, !snapshot.agents.isEmpty {
            await change(to: .agent, quietly: true)
        }
        let low = stats.diskFree > 0 && stats.diskFree < Int64(preferences.lowDiskWarningGB) * 1_000_000_000
        if low, preferences.lowDiskAlert, !warnedLowDisk {
            warnedLowDisk = true
            notify("This Mac is running out of space", "\(Format.bytes(stats.diskFree)) free. Open AgentShift to clean up.")
        } else if !low { warnedLowDisk = false }
        tidy(spaceIsLow: low)
    }

    private func update(idle: Double) {
        let store = Store(paths: paths)
        if (try? store.load(Date.self, from: Release.requestFile)) != nil {
            try? store.remove(Release.requestFile)
            updates?.updateNow()
        }
        updates?.installIfQuiet(isBusy: isBusy || isScanning || isTidying || isCheckingSetup || isReadingHistory || keyStep != nil, idle: idle)
    }

    private func tidy(spaceIsLow: Bool) {
        let stops = preferences.stopLeftovers && tidier.isDue(), cleans = preferences.cleanWhenLow && spaceIsLow
        guard isOnShift, !isTidying, !isScanning, stops || cleans else { return }
        isTidying = true
        let start = tidier, preferences = preferences
        Task {
            tidier = await Task.detached(priority: .utility) {
                var tidier = start
                if stops { await tidier.stopUnused(preferences: preferences) }
                if cleans { await tidier.freeSpace(preferences: preferences) }
                return tidier
            }.value
            isTidying = false
        }
    }

    /// Without the app nobody looks after the shift, so nothing stays paused.
    func willQuit() { try? modes.continueJobs() }

    private func keepT3CodeOpen() {
        let open = lastTable?.all.values.contains { $0.path.contains("/T3 Code") || $0.path.contains("com.t3tools.t3code.ShipIt") } ?? true
        guard preferences.keepT3CodeRunning, snapshot.state == .notRunning, !open else { t3GoneSince = nil; return }
        let since = t3GoneSince ?? Date()
        t3GoneSince = since
        t3Reopens.removeAll { Date().timeIntervalSince($0) > 600 }
        // Wait out updates, and give up if it keeps closing.
        guard Date().timeIntervalSince(since) > 12, t3Reopens.count < 3 else { return }
        t3Reopens.append(Date())
        t3GoneSince = nil
        openT3Code(activate: false)
        ActivityLog(paths: paths).add(ActivityEntry(kind: .setup, title: "Opened T3 Code", detail: "It wasn’t running."))
    }

    func openT3Code(activate: Bool = true) {
        guard let url = T3Code.bundleIDs.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else {
            message = Message(title: "T3 Code isn’t installed", text: "Install T3 Code, then open it once.")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activate
        NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    private func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "low-disk", content: content, trigger: nil))
    }

    // MARK: Modes

    func shift(toAgents: Bool) { Task { await change(to: toAgents ? .agent : .normal) } }

    private func change(to mode: MacMode, quietly: Bool = false) async {
        guard !isBusy else { return }
        handled = []
        isSwitching = true
        target = mode
        step = ""
        freedSoFar = Freed(mode == .agent ? stillClosed : [])
        hasBeenIdle = false
        defer { isSwitching = false; target = nil; step = "" }
        let modes = modes, before = earlierTable ?? lastTable
        do {
            let result = try await Task.detached {
                if mode == .normal { return try await modes.returnToNormal { name in Task { @MainActor in self.step = name } } }
                return try await modes.enterAgentMode(since: before) { name, freed in Task { @MainActor in self.step = name; self.freedSoFar = freed } }
            }.value
            withAnimation(.smooth(duration: 0.45)) { session = (try? modes.session()) ?? nil }
            // They're gone already, so nothing flickers until the next look.
            if mode == .agent, let session { plan.removeAll { app in session.closed.contains { $0.id == app.id } } }
            if !quietly, !result.problems.isEmpty {
                let names = result.problems.formatted(.list(type: .and))
                message = mode == .agent
                    ? Message(title: "Some apps stayed open", text: "\(names) didn’t quit. An app may be asking you to save something.")
                    : Message(title: "Some apps didn’t reopen", text: "Open \(names) yourself.")
            }
        } catch { if !quietly { show(error, mode == .agent ? "The shift didn’t start" : "The shift didn’t end") } }
        isSwitching = false
        target = nil
        await refresh()
    }

    /// Quitting doesn't end a shift, so say what that means first.
    func quit() {
        guard let alert = quitWarning() else { NSApp.terminate(nil); return }
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: Task { await change(to: .normal); if message == nil { NSApp.terminate(nil) } }
        case .alertSecondButtonReturn: NSApp.terminate(nil)
        default: break
        }
    }

    func quitWarning() -> NSAlert? {
        let sleeps = awake != nil ? "\(macName) can fall asleep while agents work" : nil
        let apps = stillClosed.isEmpty ? nil : "\(sleeps == nil ? "Your" : "your") apps stay closed until you shift back"
        guard isOnShift, sleeps != nil || apps != nil else { return nil }
        let alert = NSAlert()
        alert.messageText = "\(macName) is still on shift"
        alert.informativeText = "If AgentShift quits now: \([sleeps, apps].compactMap { $0 }.joined(separator: ", and "))."
        for title in ["Shift Back and Quit", "Quit Anyway", "Cancel"] { alert.addButton(withTitle: title) }
        return alert
    }

    func setChoice(_ choice: AppChoice, for app: PlannedApp) {
        preferences.appChoices[app.app.bundleID] = choice == app.advice.choice ? nil : choice
        if let i = plan.firstIndex(where: { $0.id == app.id }) { plan[i].choice = choice }
    }

    func reopen(_ app: ClosedApp) {
        Task {
            do {
                if try await modes.reopen(app.bundleID) { preferences.appChoices[app.bundleID] = .keep }
                else { message = Message(title: "\(app.name) didn’t open", text: "Try opening it yourself.") }
            } catch { show(error, "AgentShift couldn’t open \(app.name)") }
            await refresh()
        }
    }

    // MARK: Clean up

    func scan() {
        guard !isScanning, !isCleaning else { return }
        isScanning = true
        justCleaned = nil
        step = ""
        let scanner = CleanupScanner(paths: paths, preferences: preferences)
        scanTask = Task {
            let result = await Task.detached(priority: .utility) { await scanner.scan { s in Task { @MainActor in self.step = s } } }.value
            report = result
            selected = Set(result.safeItems.map(\.id))
            isScanning = false
            step = ""
        }
    }

    func clean() {
        let items = selectedItems, cleaner = Cleaner(paths: paths)
        guard !items.isEmpty, !isBusy else { return }
        isCleaning = true
        Task {
            do {
                let result = try await Task.detached(priority: .utility) { try await cleaner.clean(items) { s in Task { @MainActor in self.step = s } } }.value
                let gone = Set(result.cleaned.map(\.id))
                report?.items.removeAll { gone.contains($0.id) }
                for (item, reason) in result.skipped { if let i = report?.items.firstIndex(where: { $0.id == item.id }) { report?.items[i].blocked = reason } }
                if let report { try? Store(paths: paths).save(report, to: CleanupScanner.reportFile) }
                selected.subtract(items.map(\.id))
                stats = MachineSampler().sample()
                if !result.cleaned.isEmpty { justCleaned = result.diskFreed }
                if !result.skipped.isEmpty {
                    message = Message(title: result.cleaned.isEmpty ? "Nothing was cleaned" : "Some things were left alone",
                                      text: result.skipped.map { "\($0.item.title): \($0.reason)." }.joined(separator: "\n"))
                }
            } catch { show(error, "AgentShift couldn’t clean up") }
            isCleaning = false
            step = ""
            await refresh()
        }
    }

    // MARK: Setup

    /// For Command-R: whatever "again" means on the page you're looking at.
    func checkAgain() {
        switch page {
        case .shift: break
        case .cleanup: scan()
        case .setup: recheck()
        case .slowdowns: Task { await readHistory() }
        }
    }

    private func recheck() {
        guard !isRechecking else { return }
        isRechecking = true
        Task {
            // Long enough to read, even when the check is quick.
            async let shown: Void? = try? Task.sleep(for: .milliseconds(700))
            while isCheckingSetup { try? await Task.sleep(for: .milliseconds(100)) }
            await checkSetup()
            _ = await shown
            isRechecking = false
        }
    }

    func checkSetup() async {
        guard !isCheckingSetup else { return }
        #if DEBUG
        if Sample.isOn { return }
        #endif
        isCheckingSetup = true
        let setup = Setup(paths: paths), preferences = preferences
        checks = await Task.detached { await setup.checks(preferences: preferences) }.value
        undo = setup.undoList()
        isConnected = checks.contains { $0.id == "connected" && $0.status == .good }
        isCheckingSetup = false
    }

    func fix(_ check: SetupCheck) {
        switch check.fix {
        case .admin, .install, .turnOffConnectors: fixAll([check])
        case .openAtLogin: setOpensAtLogin(true); preferences.keepT3CodeRunning = true; Task { await checkSetup() }
        case .keepT3CodeRunning: preferences.keepT3CodeRunning = true; openT3Code(activate: false); Task { await checkSetup() }
        case .stopT3CodeNap: Setup.stopT3CodeNap(); Task { await checkSetup() }
        case .ownKey: makeKey()
        case .guide(_, let place): if let place { go(to: place) }
        case nil: break
        }
    }

    func ignore(_ check: SetupCheck, _ on: Bool) {
        preferences.ignoredChecks.removeAll { $0 == check.id }
        if on { preferences.ignoredChecks.append(check.id) }
        if let i = checks.firstIndex(where: { $0.id == check.id }) { checks[i].ignored = on }
    }

    /// Quick ones first, then the password, so nobody has to wait around for installs.
    func fixAll(_ checks: [SetupCheck]) {
        for check in checks {
            switch check.fix {
            case .openAtLogin, .keepT3CodeRunning, .stopT3CodeNap: fix(check)
            default: break
            }
        }
        let installs = checks.flatMap { check -> [[String]] in if case .install(let commands) = check.fix { commands } else { [] } }
        let folders = checks.flatMap { check -> [String] in if case .turnOffConnectors(let roots) = check.fix { roots } else { [] } }
        let wantsKey = checks.contains { $0.fix == .ownKey }
        guard !installs.isEmpty || !folders.isEmpty || checks.contains(where: \.needsPassword) else { if wantsKey { makeKey() }; return }
        // The key comes last, because it needs GitHub's tool, which may be one of the installs.
        runSetup("AgentShift couldn’t fix everything", then: { if wantsKey { self.makeKey() } }) { setup in
            try setup.turnOffConnectors(folders)
            try setup.applyAdmin(checks)
            guard !installs.isEmpty else { return }
            await MainActor.run { AppModel.shared.isInstalling = true }
            try setup.install(installs)
        }
    }

    func go(to place: SetupCheck.Place) {
        switch place {
        case .settings(let link): if let url = URL(string: link) { NSWorkspace.shared.open(url) }
        case .t3Code: openT3Code()
        case .app(let id):
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        }
    }

    func putBack(_ items: [SetupUndo]) {
        runSetup("AgentShift couldn’t put the setting back") { try $0.undo(items) }
    }

    /// Asks GitHub for a code, and waits for someone to enter it there.
    func makeKey() {
        guard keyStep == nil else { return }
        keyStep = .working("Making a key")
        let paths = paths
        keyTask = Task {
            let work = Task.detached(executorPreference: OwnThread()) {
                try GitHubKey(paths: paths).setUp(projects: T3Code(paths: paths).snapshot().projects) { step in Task { @MainActor in if AppModel.shared.keyStep != nil { AppModel.shared.keyStep = step } } }
            }
            do {
                let notes = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
                message = Message(title: "This Mac has its own GitHub key", text: (["Commits no longer need 1Password."] + notes).joined(separator: "\n"))
            } catch is CancellationError {} catch { show(error, "AgentShift couldn’t set up the key") }
            keyStep = nil
            await checkSetup()
        }
    }

    func cancelKey() { keyTask?.cancel() }

    private func runSetup(_ failure: String, then: (() -> Void)? = nil, _ work: @escaping @Sendable (Setup) async throws -> Void) {
        guard !isBusy else { return }
        isFixing = true
        let setup = Setup(paths: paths)
        Task {
            do { try await Task.detached { try await work(setup) }.value } catch is CancellationError {} catch { show(error, failure) }
            isFixing = false
            isInstalling = false
            then?()
            await checkSetup()
            await refresh()
        }
    }

    func setOpensAtLogin(_ on: Bool) {
        do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
        catch { show(error, "macOS didn’t allow that") }
        opensAtLogin = SMAppService.mainApp.status == .enabled
        saveAppState()
        if on, SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    // MARK: Slowdowns

    /// Only when someone looks, because it reads a month of history.
    func readHistory() async {
        guard !isReadingHistory else { return }
        #if DEBUG
        if Sample.isOn { return }
        #endif
        isReadingHistory = true
        let slowdowns = Slowdowns(paths: paths)
        if let fresh = await Task.detached(priority: .utility, operation: { try? slowdowns.report() }).value { self.slowdowns = fresh }
        isReadingHistory = false
    }

    /// The click test uses its own, so it never replaces what you copied.
    @ObservationIgnored var pasteboard = NSPasteboard.general

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: T3 Code connection

    var toolPath: String { Bundle.main.bundleURL.appending(path: "Contents/Helpers/agentshift").path }
    var connectPrompt: String {
        "Add an MCP server named agentshift to T3 Code for all projects. It runs this command: \"\(toolPath)\" with the argument mcp. Then use agentshift_status to check that it works."
    }

    func installCommand() {
        let link = paths.home.appending(path: ".local/bin/agentshift"), files = FileManager.default
        do {
            try files.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let old = try? files.destinationOfSymbolicLink(atPath: link.path) {
                guard old.hasSuffix("/agentshift") else { throw AgentShiftError("Another agentshift command is already there.") }
                try files.removeItem(at: link)
            }
            try files.createSymbolicLink(at: link, withDestinationURL: URL(filePath: toolPath))
            message = Message(title: "Command installed", text: "Type agentshift status in a new Terminal window to try it.")
        } catch { show(error, "AgentShift couldn’t install the command") }
    }

    private func preferencesChanged(from old: Preferences) {
        if !isAdopting { do { try modes.save(preferences) } catch { show(error, "AgentShift couldn’t save your settings") } }
        updateAwake()
        updates?.setAutomatic(preferences.installUpdates)
        if !preferences.pausePhotoAnalysis, old.pausePhotoAnalysis { try? modes.continueJobs() }
        if preferences.lowDiskAlert, !old.lowDiskAlert { allowAlerts() }
    }

    /// macOS asks once, and remembers the answer.
    private func allowAlerts() { UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in } }

    private func show(_ error: Error, _ title: String) { message = Message(title: title, text: error.localizedDescription) }
}
