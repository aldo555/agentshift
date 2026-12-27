import Foundation

public enum MacMode: String, Codable, Sendable { case normal, agent }

/// What AgentShift changed when a shift started. It is saved before anything is
/// touched and updated after every step, so a crash or restart never loses track.
public struct AgentSession: Codable, Sendable, Equatable {
    public var startedAt: Date
    public var bootTime: Date
    public var closed: [ClosedApp] = []
    public var stayedOpen: [String] = []
    public var tweaks: [SavedTweak] = []
    /// Optional so sessions saved by older versions still load.
    public var paused: [PausedJob]?
    public var tally: ShiftTally?
    public var finished = false

    /// What photo analysis would be using now, of one processor core.
    public var pausedPercent: Double { paused == nil ? 0 : tally?.photoPercent ?? 0 }
}

public struct Preferences: Codable, Sendable, Equatable {
    /// Your choice per app. Apps not listed use AgentShift's suggestion.
    public var appChoices: [String: AppChoice] = [:]
    public var keepAwake = true
    public var hideCrashDialogs = true
    public var pausePhotoAnalysis = true
    public var stopLeftovers = true
    public var takeTurns = true
    public var cleanWhenLow = false
    public var staysInAgentModeAfterRestart = false
    public var keepT3CodeRunning = false
    public var autoAgentMode = false
    public var autoAgentModeMinutes = 30
    public var autoReturn = false
    public var lowDiskAlert = false
    public var lowDiskWarningGB = 20
    public var staleProjectDays = 30
    public var extraProjectFolders: [String] = []
    public var installUpdates = true
    /// Setup items someone chose not to see as problems.
    public var ignoredChecks: [String] = []
    public init() {}

    /// Missing keys fall back to defaults, so older files keep working after an update.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = Preferences()
        appChoices = try c.decodeIfPresent([String: AppChoice].self, forKey: .appChoices) ?? d.appChoices
        keepAwake = try c.decodeIfPresent(Bool.self, forKey: .keepAwake) ?? d.keepAwake
        hideCrashDialogs = try c.decodeIfPresent(Bool.self, forKey: .hideCrashDialogs) ?? d.hideCrashDialogs
        pausePhotoAnalysis = try c.decodeIfPresent(Bool.self, forKey: .pausePhotoAnalysis) ?? d.pausePhotoAnalysis
        stopLeftovers = try c.decodeIfPresent(Bool.self, forKey: .stopLeftovers) ?? d.stopLeftovers
        takeTurns = try c.decodeIfPresent(Bool.self, forKey: .takeTurns) ?? d.takeTurns
        cleanWhenLow = try c.decodeIfPresent(Bool.self, forKey: .cleanWhenLow) ?? d.cleanWhenLow
        staysInAgentModeAfterRestart = try c.decodeIfPresent(Bool.self, forKey: .staysInAgentModeAfterRestart) ?? d.staysInAgentModeAfterRestart
        keepT3CodeRunning = try c.decodeIfPresent(Bool.self, forKey: .keepT3CodeRunning) ?? d.keepT3CodeRunning
        autoAgentMode = try c.decodeIfPresent(Bool.self, forKey: .autoAgentMode) ?? d.autoAgentMode
        autoAgentModeMinutes = try c.decodeIfPresent(Int.self, forKey: .autoAgentModeMinutes) ?? d.autoAgentModeMinutes
        autoReturn = try c.decodeIfPresent(Bool.self, forKey: .autoReturn) ?? d.autoReturn
        lowDiskAlert = try c.decodeIfPresent(Bool.self, forKey: .lowDiskAlert) ?? d.lowDiskAlert
        lowDiskWarningGB = try c.decodeIfPresent(Int.self, forKey: .lowDiskWarningGB) ?? d.lowDiskWarningGB
        staleProjectDays = try c.decodeIfPresent(Int.self, forKey: .staleProjectDays) ?? d.staleProjectDays
        extraProjectFolders = try c.decodeIfPresent([String].self, forKey: .extraProjectFolders) ?? d.extraProjectFolders
        installUpdates = try c.decodeIfPresent(Bool.self, forKey: .installUpdates) ?? d.installUpdates
        ignoredChecks = try c.decodeIfPresent([String].self, forKey: .ignoredChecks) ?? d.ignoredChecks
    }
}

/// A macOS preference changed during a shift, with the value to put back.
public struct SavedTweak: Codable, Sendable, Equatable {
    public var domain: String
    public var key: String
    /// Nil means the preference wasn't set before.
    public var original: String?
}

public protocol TweakStoring: Sendable {
    func read(domain: String, key: String) -> String?
    func write(domain: String, key: String, value: String?)
}

public struct SystemTweaks: TweakStoring {
    public init() {}
    public func read(domain: String, key: String) -> String? {
        CFPreferencesAppSynchronize(domain as CFString)
        return CFPreferencesCopyAppValue(key as CFString, domain as CFString) as? String
    }
    public func write(domain: String, key: String, value: String?) {
        CFPreferencesSetAppValue(key as CFString, value as CFString?, domain as CFString)
        CFPreferencesAppSynchronize(domain as CFString)
    }
}

public struct PlannedApp: Sendable, Identifiable, Hashable {
    public var app: RunningApp
    public var advice: AppAdvice
    public var choice: AppChoice
    public var id: String { app.bundleID }
}

public struct ModeResult: Sendable {
    public var mode: MacMode
    public var changed: [String]
    /// Apps that didn't quit, or couldn't be reopened.
    public var problems: [String]
    public var freed = Freed()
}

public struct ModeSwitcher: Sendable {
    static let sessionFile = "agent-session.json"
    static let preferencesFile = "preferences.json"

    let store: Store
    let apps: any AppControlling
    let tweaks: any TweakStoring
    let log: ActivityLog
    let bootTime: @Sendable () -> Date
    let readTable: @Sendable () -> ProcessTable
    let signal: @Sendable (Int32, Int32) -> Bool

    public init(paths: Paths, apps: (any AppControlling)? = nil, tweaks: any TweakStoring = SystemTweaks(),
                bootTime: @escaping @Sendable () -> Date = { MachineSampler.bootTime },
                readTable: @escaping @Sendable () -> ProcessTable = { ProcessTable.current() },
                signal: @escaping @Sendable (Int32, Int32) -> Bool = { kill($0, $1) == 0 }) {
        store = Store(paths: paths)
        self.apps = apps ?? SystemApps(paths: paths)
        self.tweaks = tweaks
        log = ActivityLog(paths: paths)
        self.bootTime = bootTime
        self.readTable = readTable
        self.signal = signal
    }

    public func session() throws -> AgentSession? { try store.load(AgentSession.self, from: Self.sessionFile) }
    public func mode() -> MacMode { ((try? session()) ?? nil) == nil ? .normal : .agent }
    public func preferences() -> Preferences { ((try? store.load(Preferences.self, from: Self.preferencesFile)) ?? nil) ?? Preferences() }
    public func save(_ preferences: Preferences) throws { try store.save(preferences, to: Self.preferencesFile) }

    /// What starting a shift would do, without doing it.
    public func plan(table known: ProcessTable? = nil) async -> [PlannedApp] {
        let table = known ?? readTable(), choices = preferences().appChoices
        return await apps.runningApps(table: table).map { app in
            let advice = AppPolicy.advice(for: app, table: table)
            return PlannedApp(app: app, advice: advice, choice: advice.locked ? .keep : choices[app.bundleID] ?? advice.choice)
        }
    }

    /// `before` is an earlier look at what's running, to tell how much of the processor each app uses.
    public func enterAgentMode(since before: ProcessTable? = nil, progress: @Sendable (String, Freed) -> Void = { _, _ in }) async throws -> ModeResult {
        guard let lock = try store.lock() else { throw AgentShiftError("AgentShift is already making changes. Try again in a moment.") }
        defer { lock.release() }
        // An unreadable session must stop here: replacing it would forget which apps to reopen.
        var session = try session() ?? AgentSession(startedAt: Date(), bootTime: bootTime())
        let resuming = session.finished
        session.finished = false
        session.stayedOpen = []
        if session.tally == nil {
            let jobs = Turns(paths: store.paths).today()
            session.tally = ShiftTally(jobsBefore: jobs.allJobs, waitedBefore: jobs.allWaited)
        }
        try store.save(session, to: Self.sessionFile)

        if preferences().hideCrashDialogs, !session.tweaks.contains(where: { $0.key == "DialogType" }) {
            let domain = "com.apple.CrashReporter", key = "DialogType"
            session.tweaks.append(SavedTweak(domain: domain, key: key, original: tweaks.read(domain: domain, key: key)))
            try store.save(session, to: Self.sessionFile)
            tweaks.write(domain: domain, key: key, value: "none")
        }

        var closedNow: [RunningApp] = []
        let table = readTable()
        for item in await plan(table: table) where item.choice == .close {
            progress(item.app.name, Freed(session.closed))
            if try await close(item.app, &session, cpuPercent: before.map { Busy.percent(item.app, table, $0) }) { closedNow.append(item.app) }
        }
        await subtractSurvivors(of: closedNow, table, from: &session)
        let freed = Freed(session.closed.filter { app in closedNow.contains { $0.bundleID == app.bundleID } }), names = closedNow.map(\.name)
        session.finished = true
        try store.save(session, to: Self.sessionFile)
        if !resuming || !closedNow.isEmpty {
            log.add(ActivityEntry(kind: .agentMode, title: "Started a shift", detail: [Self.summary("Closed", names, "Didn’t quit", session.stayedOpen), freed.sentence ?? ""].filter { !$0.isEmpty }.joined(separator: " ")))
        }
        return ModeResult(mode: .agent, changed: names, problems: session.stayedOpen, freed: freed)
    }

    /// Closes one app and remembers it. Returns false if it didn't quit.
    private func close(_ app: RunningApp, _ session: inout AgentSession, cpuPercent: Double? = nil) async throws -> Bool {
        var record = ClosedApp(bundleID: app.bundleID, name: app.name, path: app.path, hidden: app.hidden || !app.hasWindows, job: app.job)
        record.memory = app.memory
        record.cpuPercent = cpuPercent
        let known = session.closed.firstIndex { $0.bundleID == app.bundleID }
        if let known { record = session.closed[known] } else { session.closed.append(record) }
        // Written before quitting: if AgentShift dies right here, the app still comes back.
        try store.save(session, to: Self.sessionFile)

        let quit = await apps.quit(app)
        if quit {
            if let job = record.job, job.restartsItself, !record.jobUnloaded {
                record.jobUnloaded = await apps.unload(job)
            }
            if let i = session.closed.firstIndex(where: { $0.bundleID == app.bundleID }) { session.closed[i] = record }
        } else {
            if known == nil { session.closed.removeAll { $0.bundleID == app.bundleID } }
            session.stayedOpen.append(app.name)
        }
        try store.save(session, to: Self.sessionFile)
        return quit
    }

    /// A helper can outlive its app. What it still holds wasn't freed.
    private func subtractSurvivors(of closed: [RunningApp], _ before: ProcessTable, from session: inout AgentSession) async {
        func held(_ app: RunningApp, _ now: ProcessTable) -> Int64 {
            app.processes.compactMap { pid in now.all[pid].flatMap { $0.started == before.all[pid]?.started ? $0.memory : nil } }.reduce(0, +)
        }
        guard !closed.isEmpty else { return }
        var now = readTable()
        if closed.contains(where: { held($0, now) > 0 }) {
            // Most are only a moment late.
            try? await Task.sleep(for: .seconds(1))
            now = readTable()
        }
        for app in closed {
            let left = held(app, now)
            if left > 0, let i = session.closed.firstIndex(where: { $0.bundleID == app.bundleID }) { session.closed[i].memory = max(0, (session.closed[i].memory ?? 0) - left) }
        }
    }

    /// Closes one more app during a shift.
    public func closeDuringShift(_ bundleID: String) async throws -> Bool {
        guard let lock = try store.lock() else { throw AgentShiftError("AgentShift is already making changes. Try again in a moment.") }
        defer { lock.release() }
        guard var session = try session(), let item = await plan().first(where: { $0.id == bundleID }), !item.advice.locked else { return false }
        return try await close(item.app, &session)
    }

    // MARK: macOS background jobs

    /// Pauses macOS background jobs that are busy. Returns the names of the ones it paused.
    @discardableResult
    public func pauseBusyJobs(_ now: ProcessTable, before: ProcessTable) throws -> [String] {
        guard preferences().pausePhotoAnalysis else { return [] }
        let busy = BackgroundJobs.busy(now, before: before)
        guard !busy.isEmpty, let lock = try store.lock() else { return [] }
        defer { lock.release() }
        guard var session = try session(), session.finished else { return [] }
        let first = session.paused == nil
        let jobs = busy.map(\.job)
        // Written first, so a paused job is always continued later.
        session.paused = (session.paused ?? []).filter { !jobs.contains($0) } + jobs
        var tally = session.tally ?? ShiftTally()
        tally.photoPercent = max(tally.photoPercent, busy.reduce(0) { $0 + $1.percent })
        session.tally = tally
        try store.save(session, to: Self.sessionFile)
        for job in jobs { _ = signal(job.pid, SIGSTOP) }
        if first {
            log.add(ActivityEntry(kind: .agentMode, title: "Paused photo analysis",
                                  detail: "macOS was using \((busy.reduce(0) { $0 + $1.percent } / 100).formatted(.number.precision(.fractionLength(0...1)))) of this Mac’s processor cores for it. It continues after the shift."))
        }
        return Array(Set(jobs.map(\.name)))
    }

    /// Adds what was tidied up by itself to the shift that's on.
    func note(_ result: CleanupResult) throws {
        guard !result.cleaned.isEmpty, let lock = try store.lock() else { return }
        defer { lock.release() }
        guard var session = try session() else { return }
        let programs = result.cleaned.filter(\.usesMemory)
        var tally = session.tally ?? ShiftTally()
        tally.stopped += programs.count
        tally.stoppedMemory += programs.reduce(0) { $0 + $1.bytes }
        tally.diskCleaned += result.diskFreed
        session.tally = tally
        try store.save(session, to: Self.sessionFile)
    }

    private func continueJobs(_ session: inout AgentSession) throws {
        guard let paused = session.paused else { return }
        let table = readTable()
        for job in paused where BackgroundJobs.isSame(job, table) { _ = signal(job.pid, SIGCONT) }
        session.paused = nil
        try store.save(session, to: Self.sessionFile)
    }

    /// Lets paused jobs continue without ending the shift.
    public func continueJobs() throws {
        guard let lock = try store.lock() else { return }
        defer { lock.release() }
        guard var session = try session() else { return }
        try continueJobs(&session)
    }

    public func returnToNormal(progress: @Sendable (String) -> Void = { _ in }) async throws -> ModeResult {
        guard let lock = try store.lock() else { throw AgentShiftError("AgentShift is already making changes. Try again in a moment.") }
        defer { lock.release() }
        guard var session = try session() else { return ModeResult(mode: .normal, changed: [], problems: []) }

        try continueJobs(&session)
        for tweak in session.tweaks { tweaks.write(domain: tweak.domain, key: tweak.key, value: tweak.original) }
        session.tweaks = []
        try store.save(session, to: Self.sessionFile)

        var reopened: [String] = [], failed: [String] = []
        for app in session.closed {
            progress(app.name)
            let running = await apps.isRunning(app)
            if running && !app.jobUnloaded { reopened.append(app.name) }
            else if await apps.reopen(app) { reopened.append(app.name) }
            else { failed.append(app.name) }
            session.closed.removeAll { $0.bundleID == app.bundleID }
            try store.save(session, to: Self.sessionFile)
        }
        try store.remove(Self.sessionFile)
        log.add(ActivityEntry(kind: failed.isEmpty ? .normalMode : .warning, title: "Ended the shift",
                              detail: Self.summary("Reopened", reopened, "Couldn’t reopen", failed)))
        return ModeResult(mode: .normal, changed: reopened, problems: failed)
    }

    /// Brings one app back without ending the shift.
    public func reopen(_ bundleID: String) async throws -> Bool {
        guard let lock = try store.lock() else { throw AgentShiftError("AgentShift is already making changes. Try again in a moment.") }
        defer { lock.release() }
        guard var session = try session(), let app = session.closed.first(where: { $0.bundleID == bundleID }) else { return false }
        guard await apps.reopen(app) else { return false }
        session.closed.removeAll { $0.bundleID == bundleID }
        try store.save(session, to: Self.sessionFile)
        return true
    }

    public enum StartupAction: Sendable, Equatable { case none, resumeAgentMode, returnToNormal }

    /// Decides what to do when AgentShift starts and finds an agent session from before.
    public func startupAction() -> StartupAction {
        guard let session = (try? session()) ?? nil else { return .none }
        let restarted = abs(session.bootTime.timeIntervalSince(bootTime())) > 60
        if restarted { return preferences().staysInAgentModeAfterRestart ? .resumeAgentMode : .returnToNormal }
        return session.finished ? .none : .resumeAgentMode
    }

    /// After a restart macOS has loaded every job again, so nothing is unloaded any more.
    public func noteRestart() throws {
        guard var session = try session() else { return }
        session.bootTime = bootTime()
        session.paused = nil
        for i in session.closed.indices { session.closed[i].jobUnloaded = false }
        try store.save(session, to: Self.sessionFile)
    }

    static func summary(_ a: String, _ first: [String], _ b: String, _ second: [String]) -> String {
        [(a, first), (b, second)].filter { !$0.1.isEmpty }.map { "\($0.0): \($0.1.joined(separator: ", "))." }.joined(separator: " ")
    }
}
