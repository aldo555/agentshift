import CryptoKit
import Foundation

/// The same few operations for the command line tool and for agents in T3 Code.
public struct Remote: Sendable {
    public let paths: Paths
    public let modes: ModeSwitcher
    public init(paths: Paths = .standard) { self.paths = paths; modes = ModeSwitcher(paths: paths) }

    public struct Status: Codable, Sendable {
        public var name: String
        public var onShift: Bool
        public var onShiftSince: Date?
        public var closedApps: [String]
        /// What the shift gave back, such as "3 GB of memory and 4% of the processor".
        public var freed: String?
        /// What else the shift does, and what came of it so far.
        public var alsoThisShift: [ShiftEffect]
        public var t3Code: String
        public var agents: [Agent]
        /// Plain answers to "is anything slowing this Mac down?"
        public var slowedBy: [String]
        /// Of the whole processor, all cores together.
        public var cpuPercent: Int
        public var memoryUsed: String
        public var memoryTotal: String
        public var memoryPressure: String
        public var tooHot: Bool
        /// Only for laptops, such as "On battery, 64%".
        public var power: String?
        public var diskFree: String
        public var canClean: String?
        /// This user's programs that use the processor most right now, such as "Raycast: 57% of one core, 53 MB".
        public var busiest: [String]
        public var processorCores: Int
        public var paused: [String]
        /// Builds, typechecks and tests started with `agentshift run`.
        public var heavyJobs: HeavyJobs
        public var appIsOpen: Bool
    }

    public struct HeavyJobs: Codable, Sendable {
        public var running: [String]
        /// How many this Mac does best at once. Others wait for their turn.
        public var bestAtOnce: Int
        public var today: Int
        public var waitedToday: Int
    }

    public struct Agent: Codable, Sendable {
        public var title: String
        public var project: String?
        public var status: String
        public var needsUser: Bool
        public var startedAt: Date?
        public var uses: String
    }

    static func agents(_ list: [T3Agent]) -> [Agent] {
        list.map { a in
            // Usage is found by folder, so agents in the same folder can't be told apart.
            let shared = a.folder != nil && list.filter { $0.folder == a.folder }.count > 1
            let uses = "\(Format.memory(a.memory)) of memory, \(Int(a.cpuPercent.rounded()))% of one core" + (shared ? ", together with the other agents in this folder" : "")
            return Agent(title: a.title, project: a.project, status: a.statusText, needsUser: a.needsYou, startedAt: a.startedAt, uses: uses)
        }
    }

    static func slowdowns(_ m: MachineStats, pressure: String, hot: Bool, lowPower: Bool = false, lowGB: Int, busiest: [Busy], cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> [String] {
        var list: [String] = []
        if lowPower { list.append("Low Power Mode is on.") }
        if hot { list.append("The Mac is hot, so macOS is slowing it down.") }
        if pressure != "normal" { list.append("Memory is nearly full.") }
        // Names a program only when it causes at least half of it. Many small ones, such as a test run, have no single culprit.
        let culprit = busiest.first.flatMap { Double($0.cpuPercent) >= m.cpuPercent * Double(cores) / 2 ? $0.name : nil }
        if m.cpuPercent >= 85 { list.append("The processor is \(Int(m.cpuPercent.rounded()))% busy\(culprit.map { ", mostly with \($0)" } ?? "").") }
        if m.diskFree > 0, m.diskFree < Int64(lowGB) * 1_000_000_000 { list.append("Only \(Format.bytes(m.diskFree)) of space is free.") }
        return list.isEmpty ? [nothingSlow] : list
    }
    static let nothingSlow = "Nothing right now."

    /// The same verdict as `agentshift status`, for the app: what slows this Mac down now, and otherwise whether it can take more work.
    public static func strain(_ m: MachineStats, lowGB: Int, now: ProcessTable, before: ProcessTable?) -> [String] {
        let info = ProcessInfo.processInfo
        return slowdowns(m, pressure: memoryPressure, hot: [.serious, .critical].contains(info.thermalState), lowPower: info.isLowPowerModeEnabled, lowGB: lowGB,
                         busiest: before.map { Busy.top(now, before: $0) } ?? []).filter { $0 != nothingSlow }
    }

    public func status() async -> Status {
        let sampler = MachineSampler()
        _ = sampler.sample()
        let before = ProcessTable.current(details: false)
        try? await Task.sleep(for: .milliseconds(700))
        let machine = sampler.sample()
        var snap = T3Code(paths: paths).snapshot()
        let now = ProcessTable.current()
        T3Code.addUsage(&snap, table: now, previous: before)
        let busiest = Busy.top(now, before: before), hot = [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        let session = (try? modes.session()) ?? nil
        let report = CleanupScanner(paths: paths, preferences: modes.preferences()).lastReport()
        let turns = Turns(paths: paths), today = turns.today()
        let power = PowerState.current(), name = T3Code(paths: paths).macName()
        let effects = session == nil ? [] : ShiftEffect.list(modes.preferences(), session: session, jobs: today, power: power, name: name)
        let state = switch snap.state {
        case .notInstalled: "not installed"
        case .notRunning: "not running"
        case .running: "running"
        case .unreadable(let why): "running, but unreadable: \(why)"
        }
        return Status(
            name: name, onShift: session != nil, onShiftSince: session?.startedAt, closedApps: session?.closed.map(\.name) ?? [],
            freed: Freed(session?.closed ?? [], pausedPercent: session?.pausedPercent ?? 0).text, alsoThisShift: effects,
            t3Code: state, agents: Self.agents(snap.agents),
            slowedBy: Self.slowdowns(machine, pressure: Self.memoryPressure, hot: hot, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, lowGB: modes.preferences().lowDiskWarningGB, busiest: busiest), cpuPercent: Int(machine.cpuPercent.rounded()),
            memoryUsed: Format.memory(machine.memoryUsed), memoryTotal: Format.memory(machine.memoryTotal),
            memoryPressure: Self.memoryPressure, tooHot: hot, power: power.text,
            diskFree: Format.bytes(machine.diskFree),
            canClean: report.map { "\(Format.bytes($0.safeDiskBytes)) as of \($0.scannedAt.formatted(date: .abbreviated, time: .shortened))" },
            busiest: busiest.map { "\($0.name): \($0.cpuPercent)% of one core, \($0.memory)" }, processorCores: ProcessInfo.processInfo.activeProcessorCount, paused: Array(Set(session?.paused?.map(\.name) ?? [])),
            heavyJobs: HeavyJobs(running: turns.running().map(\.command), bestAtOnce: turns.limit, today: today.jobs, waitedToday: today.waited), appIsOpen: AppLocation.isAppRunning)
    }

    static var memoryPressure: String {
        var level: Int32 = 1, size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return level >= 4 ? "critical" : level >= 2 ? "high" : "normal"
    }

    // MARK: Shifts

    public func start() async throws -> String {
        // Two looks, a second apart, show how much of the processor each app uses.
        let before = ProcessTable.current(details: false)
        try? await Task.sleep(for: .seconds(1))
        let result = try await modes.enterAgentMode(since: before)
        var text = Self.text(result)
        if await AppLocation.openInBackground() { if modes.preferences().keepAwake { text += "\n" + (PowerState.current().advice ?? "This Mac stays awake until the shift ends.") } }
        else { text += "\nThe AgentShift app isn’t open, so this Mac may fall asleep. Open AgentShift on this Mac." }
        return text
    }

    public func end() async throws -> String { Self.text(try await modes.returnToNormal()) }

    // MARK: Apps

    public enum Choice: String, CaseIterable, Sendable { case close, keep, automatic }

    struct Match { var id: String; var name: String; var locked = false }

    /// Finds an app by name or bundle ID among the ones that are open, closed by a shift, or installed.
    func find(_ query: String) async throws -> Match {
        let wanted = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !wanted.isEmpty else { throw AgentShiftError("Say which app.") }
        var known = await modes.plan().map { Match(id: $0.id, name: $0.app.name, locked: $0.advice.locked) }
        known += ((try? modes.session()) ?? nil)?.closed.map { Match(id: $0.bundleID, name: $0.name) } ?? []
        func pick(_ list: [Match]) throws -> Match? {
            let exact = list.filter { $0.name.lowercased() == wanted || $0.id.lowercased() == wanted }
            let close = Dictionary((exact.isEmpty ? list.filter { $0.name.lowercased().contains(wanted) } : exact).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            if close.count > 1 { throw AgentShiftError("\"\(query)\" could be \(close.values.map(\.name).sorted().formatted(.list(type: .or))). Use the full name.") }
            return close.values.first
        }
        if let match = try pick(known) { return match }
        let installed = SystemApps.installed(home: paths.home).filter { $0.name.lowercased().contains(wanted) }
            .compactMap { app in Bundle(path: app.path)?.bundleIdentifier.map { Match(id: $0, name: app.name) } }
        if let match = try pick(installed) { return match }
        throw AgentShiftError("AgentShift didn’t find an app called \(query).")
    }

    /// Chooses what a shift does with an app, and does it right away if a shift is on.
    public func choose(_ choice: Choice, for query: String) async throws -> String {
        let app = try await find(query)
        if app.locked || AppPolicy.locked[app.id] != nil { throw AgentShiftError("\(app.name) always stays open.") }
        var preferences = modes.preferences()
        preferences.appChoices[app.id] = choice == .automatic ? nil : AppChoice(rawValue: choice.rawValue)
        try modes.save(preferences)
        let session = (try? modes.session()) ?? nil
        switch choice {
        case .automatic: return "AgentShift decides about \(app.name) again."
        case .keep:
            guard let session, session.closed.contains(where: { $0.bundleID == app.id }) else { return "\(app.name) stays open during a shift." }
            return try await modes.reopen(app.id) ? "Opened \(app.name). It stays open during a shift from now on." : "\(app.name) stays open from the next shift, but it didn’t open now."
        case .close:
            guard session != nil, await modes.plan().contains(where: { $0.id == app.id }) else { return "\(app.name) closes when a shift starts, and reopens after." }
            return try await modes.closeDuringShift(app.id) ? "Closed \(app.name). It reopens when the shift ends." : "\(app.name) didn’t quit. It may be asking to save something."
        }
    }

    // MARK: Settings

    var opensAtLogin: Bool { ((try? Store(paths: paths).load(AppState.self, from: AppState.file)) ?? nil)?.opensAtLogin ?? false }

    public func settingsText() -> String {
        let p = modes.preferences(), login = opensAtLogin
        return SettingsList.all.map { "\($0.name): \(SettingsList.value($0, p, opensAtLogin: login).text). \($0.about)" }.joined(separator: "\n")
    }

    public func change(_ changes: [String: Any]) throws -> String {
        guard !changes.isEmpty else { throw AgentShiftError("Say which settings to change.") }
        // Everything is checked before anything is changed.
        let parsed = try changes.sorted { $0.key < $1.key }.map { name, raw in
            guard let item = SettingsList.all.first(where: { $0.name == name }) else {
                throw AgentShiftError("AgentShift has no setting called \(name). It has \(SettingsList.all.map(\.name).joined(separator: ", ")).")
            }
            return (item, try SettingsList.parse(item, raw))
        }
        for case (let item, .on(let on)) in parsed where item.name == SettingsList.openAtLogin { try AppLocation.setOpensAtLogin(on) }
        var p = modes.preferences()
        for (item, value) in parsed { SettingsList.apply(item, value, to: &p) }
        try modes.save(p)
        var text = parsed.map { "\($0.0.name) is now \($0.1.text)." }
        let names = Set(parsed.map(\.0.name))
        if names.contains("low_space_gb"), !p.lowDiskAlert, !p.cleanWhenLow { text.append("Nothing uses it yet: low_space_alert and clean_when_low are both off.") }
        if names.contains("automatic_after_minutes"), !p.autoAgentMode { text.append("Nothing uses it yet: automatic_shifts is off.") }
        if names.contains("low_space_alert"), p.lowDiskAlert, !AppLocation.isAppRunning { text.append("Alerts only show while the AgentShift app is open.") }
        if names.contains("automatic_shifts"), p.autoAgentMode, !AppLocation.isAppRunning { text.append("Automatic shifts only start while the AgentShift app is open.") }
        return text.joined(separator: "\n")
    }

    // MARK: Setup

    static func problem(_ list: [String], _ known: [String], _ what: String) throws {
        guard !list.isEmpty else { throw AgentShiftError("Say what to \(what), by id.") }
        if let missing = list.first(where: { !known.contains($0) }) { throw AgentShiftError("There’s nothing to \(what) called \(missing).\(known.isEmpty ? "" : " There is \(known.joined(separator: ", ")).")") }
    }

    /// Fixes what it can. Anything that needs the administrator password comes back as a command to run with it,
    /// and anything only a person can do comes back as steps. "all" means everything Setup found.
    public func fix(_ ids: [String], password: Data? = nil) async throws -> String {
        let setup = Setup(paths: paths)
        let checks = await setup.checks(preferences: modes.preferences()).filter { $0.status == .attention }
        let open = checks.filter(\.needsFixing)
        if ids == ["all"], open.isEmpty { return "There’s nothing to fix." }
        let ids = ids == ["all"] ? open.map(\.id) : ids
        try Self.problem(ids, checks.map(\.id), "fix")
        let chosen = checks.filter { ids.contains($0.id) }
        var out: [String] = [], admin: [SetupCheck] = []
        for check in chosen {
            switch check.fix {
            case .admin: admin.append(check)
            case .openAtLogin: out.append(try change([SettingsList.openAtLogin: true, "keep_t3_code_open": true]))
            case .keepT3CodeRunning: out.append(try change(["keep_t3_code_open": true]))
            case .stopT3CodeNap: Setup.stopT3CodeNap(); out.append("App Nap is off for T3 Code. It applies the next time T3 Code opens.")
            case .turnOffConnectors(let roots): try setup.turnOffConnectors(roots); out.append("Connectors are off in \(roots.joined(separator: ", ")). Agents that start there from now on don’t load them. To undo it: put back connectors.")
            case .ownKey: out.append("""
                \(check.headline): run this in the background and read what it prints. It shows a code for the user.
                  \(Setup.quote(AppLocation.tool)) github-key
                Tell the user to open the page it names, on any device, and enter the code within 15 minutes. GitHub calls it GitHub CLI and lists more access than this uses. It’s used once to add the key, then forgotten. The command finishes by itself.
                """)
            case .install(let commands): out.append("\(check.headline): run this. It can take a few minutes.\n" + commands.map { "  " + $0.map(Setup.quote).joined(separator: " ") }.joined(separator: "\n"))
            case .guide(let steps, _): out.append("\(check.headline). \(check.agentCanHelp ? "You can do this yourself once the user agrees. In the app, it says:" : "Only the user can do this one. Give them these steps:")\n" + Self.numbered(steps, indent: "  "))
            case nil: break
            }
        }
        if !admin.isEmpty {
            if let password { try setup.applyAdmin(admin, password: password); out.append("Fixed: \(admin.map(\.title).joined(separator: ", ")).") }
            else { out.append(Self.needsPassword("fix", admin.map(\.id))) }
        }
        return out.joined(separator: "\n")
    }

    /// Hides setup items the user doesn't care about, or lists them again.
    public func ignore(_ ids: [String], _ on: Bool) async throws -> String {
        var p = modes.preferences()
        let checks = await Setup(paths: paths).checks(preferences: p)
        try Self.problem(ids, on ? checks.filter(\.needsFixing).map(\.id) : p.ignoredChecks, on ? "ignore" : "list again")
        p.ignoredChecks = on ? p.ignoredChecks + ids.filter { !p.ignoredChecks.contains($0) } : p.ignoredChecks.filter { !ids.contains($0) }
        try modes.save(p)
        let names = ids.map { id in checks.first { $0.id == id }?.headline ?? id }.joined(separator: ", ")
        return on ? "Setup doesn’t count these as problems any more: \(names)." : "Setup looks at these again: \(names)."
    }

    public func slowdowns(days: Int = Slowdowns.days, project: String? = nil) throws -> String {
        guard (1...90).contains(days) else { throw AgentShiftError("The number of days can be 1 to 90.") }
        return try Slowdowns(paths: paths).report(days: days, project: project).text(takesTurns: modes.preferences().takeTurns)
    }

    /// For someone at a terminal, or an agent that passes the code on.
    public func githubKey(_ say: (String) -> Void) throws -> String {
        let notes = try GitHubKey(paths: paths).setUp(projects: T3Code(paths: paths).snapshot().projects) { step in
            switch step {
            case .working(let what): say("\(what)…")
            case .approve(let code, let page): say("Open \(page.absoluteString) on any device and enter this code: \(code)\nWaiting for up to 15 minutes…")
            }
        }
        return (["This Mac has its own GitHub key. Commits no longer need 1Password. To undo it: put back \(GitHubKey.id)."] + notes).joined(separator: "\n")
    }

    static func numbered(_ steps: [String], indent: String) -> String { steps.enumerated().map { "\(indent)\($0 + 1). \($1)" }.joined(separator: "\n") }

    public func putBack(_ ids: [String], password: Data? = nil) throws -> String {
        let setup = Setup(paths: paths), list = setup.undoList()
        try Self.problem(ids, list.map(\.id), "put back")
        let items = list.filter { ids.contains($0.id) }
        if password == nil, items.contains(where: \.needsPassword) { return Self.needsPassword("put-back", items.map(\.id)) }
        try setup.undo(items, password: password)
        return "Put back: \(items.map(\.title).joined(separator: ", "))."
    }

    static func needsPassword(_ command: String, _ ids: [String]) -> String {
        """
        \(ids.joined(separator: ", ")) needs this Mac’s administrator password. Ask the user for it in a private way, never in chat. In T3 Code, use request_secret with delivery "file". Then run this with the file it gives you:
        \(Setup.quote(AppLocation.tool)) \(command) \(ids.joined(separator: " ")) --password-stdin < "$PASSWORD_FILE"
        """
    }

    public func logText(_ limit: Int) -> String {
        let list = ActivityLog(paths: paths).recent(max(1, min(limit, 200)))
        return list.isEmpty ? "AgentShift hasn’t done anything yet."
            : list.map { "\($0.date.formatted(date: .abbreviated, time: .shortened))  \($0.title). \($0.detail)" }.joined(separator: "\n")
    }

    public func clean(_ ids: Set<String>, confirmed: Bool) async throws -> String {
        guard let report = CleanupScanner(paths: paths, preferences: modes.preferences()).lastReport() else { throw AgentShiftError("Scan first.") }
        guard !ids.isEmpty else { throw AgentShiftError("List the ids to clean.") }
        let items = report.items.filter { ids.contains($0.id) }
        if let missing = ids.subtracting(items.map(\.id)).sorted().first { throw AgentShiftError("\(missing) isn’t in the last scan.") }
        if !confirmed, let risky = items.first(where: { $0.safety != .safe }) {
            throw AgentShiftError("\(risky.title) isn’t marked safe. Tell the user this, and clean it only after they agree to that item:\n\(Self.text(risky.facts, indent: "  "))")
        }
        return Self.text(try await Cleaner(paths: paths).clean(items))
    }

    public func planText() async -> String {
        let plan = await modes.plan(), choices = modes.preferences().appChoices
        let line = { (p: PlannedApp) in
            let why = p.advice.locked ? "Always stays open. \(p.advice.reason)" : choices[p.id] != nil ? "The user chose this" : "Automatic. \(p.advice.reason)"
            return "  \(p.app.name) (\(Format.memory(p.app.memory))): \(why)"
        }
        return "Would close:\n" + plan.filter { $0.choice == .close }.map(line).joined(separator: "\n")
            + "\nWould keep:\n" + plan.filter { $0.choice == .keep }.map(line).joined(separator: "\n")
    }

    public static func text(_ r: ModeResult) -> String {
        let head = r.mode == .agent ? "The shift has started." : "The shift is over."
        let verb = r.mode == .agent ? "Closed" : "Reopened"
        let bad = r.mode == .agent ? "Didn’t quit" : "Couldn’t reopen"
        return ([head] + (r.changed.isEmpty ? [] : ["\(verb): \(r.changed.joined(separator: ", "))."])
            + (r.freed.sentence.map { [$0] } ?? [])
            + (r.problems.isEmpty ? [] : ["\(bad): \(r.problems.joined(separator: ", "))."])).joined(separator: "\n")
    }

    public static func text(_ report: CleanupReport) -> String {
        var out = report.warning.map { [$0] } ?? []
        for verdict in CleanupItem.Verdict.allCases {
            let items = report.items.filter { $0.verdict == verdict }
            if items.isEmpty { continue }
            out.append("\n\(verdict.title)\(verdict == .soon || verdict == .gone ? " (ask the user first)" : ""):" + (verdict.note.map { " " + $0 } ?? ""))
            for i in items {
                out.append("  [\(i.id)] \(i.title), \(size(i)). \(i.answer)" + (verdict == .stops && i.safety == .review ? " Ask the user first." : ""))
            }
        }
        if !report.notes.isEmpty {
            out.append("\nBig, but never touched by AgentShift:")
            out += report.notes.map { "  \($0.title), \(Format.bytes($0.bytes)). \($0.why)" }
        }
        if !report.items.isEmpty { out.append("\nTo see exactly what goes, what stays and how something comes back, ask to explain its id.") }
        return out.isEmpty ? "Nothing to clean." : out.joined(separator: "\n")
    }

    static func size(_ i: CleanupItem) -> String {
        i.action == .prunePnpm ? "size unknown" : i.usesMemory ? Format.memory(i.bytes) + " memory" : Format.bytes(i.bytes)
    }

    static func text(_ facts: [Fact], indent: String) -> String { facts.map { "\(indent)\($0.label): \($0.text)" }.joined(separator: "\n") }

    /// For someone who isn't sure whether something is fine to delete.
    public func explain(_ ids: [String]) throws -> String {
        guard let report = CleanupScanner(paths: paths, preferences: modes.preferences()).lastReport() else { throw AgentShiftError("Scan first.") }
        guard !ids.isEmpty else { throw AgentShiftError("Say what to explain, by id.") }
        return try ids.map { id in
            guard let item = report.items.first(where: { $0.id == id }) else { throw AgentShiftError("\(id) isn’t in the last scan.") }
            return "\(item.title), \(Self.size(item)). \(item.verdict.title). \(item.answer)\n" + Self.text(item.facts, indent: "  ")
        }.joined(separator: "\n\n")
    }

    public static func text(_ r: CleanupResult) -> String {
        var out = [r.cleaned.isEmpty ? "Nothing was cleaned." : "Cleaned: \(r.cleaned.map(\.title).joined(separator: ", "))."]
        if r.diskFreed > 0 { out.append("Freed up to \(Format.bytes(r.diskFreed)).") }
        out += r.skipped.map { "Left alone: \($0.item.title). \($0.reason)." }
        return out.joined(separator: "\n")
    }

    public static func text(_ checks: [SetupCheck]) -> String {
        SetupCheck.Group.allCases.map { group in
            "\(group.rawValue):\n" + checks.filter { $0.group == group }.map { c in
                let mark = c.status == .good ? "OK  " : c.status == .attention ? "FIX " : "?   "
                if c.status == .attention, c.ignored { return "  --  [\(c.id)] \(c.headline). The user chose to ignore this, so don’t bring it up." }
                var line = "  \(mark)[\(c.id)] \(c.headline). \(c.detail)"
                switch c.fix {
                case .admin(let commands, _): line += "\n        Can be fixed with the administrator password. It runs: " + Setup.commandText(commands).replacingOccurrences(of: "\n", with: "; ")
                case .guide(let steps, _): if c.status == .attention { line += "\n        \(c.agentCanHelp ? "An agent can do this once the user agrees" : "Only the user can do this one"):\n" + numbered(steps, indent: "        ") }
                case .install(let commands): line += "\n        Can be fixed by installing: " + commands.map { $0.map(Setup.quote).joined(separator: " ") }.joined(separator: "; ")
                case .openAtLogin, .keepT3CodeRunning, .stopT3CodeNap, .turnOffConnectors: line += "\n        Can be fixed without a password."
                case .ownKey: line += "\n        Can be fixed once the user enters a code on GitHub."
                case nil: break
                }
                if !c.facts.isEmpty { line += "\n" + text(c.facts, indent: "        ") }
                return line
            }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

/// A small MCP server over standard input and output, so agents can use AgentShift.
public struct MCPServer: Sendable {
    let remote: Remote
    public init(remote: Remote) { self.remote = remote }

    static let tools: [[String: Any]] = [
        tool("agentshift_status", "See whether this Mac is on shift for agents or in normal use, which T3 Code agents are working, its processor, memory and free space, and which programs are busiest. During a shift it also says what the shift freed and did so far. Use this when the user asks how the Mac is doing, why it’s slow or what a shift does for them.", readOnly: true),
        tool("agentshift_preview", "List which apps starting a shift would close and keep, without changing anything.", readOnly: true),
        tool("agentshift_start", "Start a shift: close the apps agents don’t need, keep this Mac awake and quiet macOS background work. The apps are remembered and reopen when the shift ends. Never closes T3 Code. Use when the user asks to turn the shift on, shift to agents or start agent mode, and tell them what it freed."),
        tool("agentshift_end", "End the shift: give this Mac back for normal use and reopen the apps AgentShift closed. Use when the user asks to turn the shift off or get their Mac back."),
        tool("agentshift_set_app", "Choose whether an app closes or stays open during shifts. If a shift is on, it also happens now: keep opens an app the shift closed, close quits it until the shift ends.",
             properties: ["app": ["type": "string", "description": "The app’s name, such as Raycast."],
                          "choice": ["type": "string", "enum": Remote.Choice.allCases.map(\.rawValue), "description": "close, keep, or automatic to let AgentShift decide."]], required: ["app", "choice"]),
        tool("agentshift_settings", "Read every AgentShift setting, with what it does.", readOnly: true),
        tool("agentshift_change_settings", "Change one or more AgentShift settings. Pass only the ones to change.", properties: SettingsList.schema),
        tool("agentshift_scan", "Look for things to clean up: programs left running, stale project dependencies, caches and old simulators. Says for each whether it’s safe to delete. Changes nothing. Can take a minute. When the user is unsure about something, pass its id in explain to get what it is, exactly what goes, what stays and how it comes back.",
             properties: ["explain": ["type": "array", "items": ["type": "string"], "description": "Ids from the last scan to explain, instead of scanning again."]], readOnly: true),
        tool("agentshift_clean", "Clean items from the last scan by id. Tell the user what will be cleaned first. Anything an agent is using is skipped.",
             properties: ["ids": ["type": "array", "items": ["type": "string"], "description": "Item ids from agentshift_scan."],
                          "user_agreed": ["type": "boolean", "description": "Needed for anything the scan says to ask about first. Set it only after the user agreed to clean those exact items."]], required: ["ids"], destructive: true),
        tool("agentshift_setup_check", "Check whether this Mac can run agents unattended and at full speed: power, login, updates, remote access and tools. Changes nothing.", readOnly: true),
        tool("agentshift_fix", "Fix problems found by agentshift_setup_check, by id. Fixes that need the administrator password or an install return the command to run. What only the user can do returns the steps to give them. Do this when the user asks to fix them.",
             properties: ["ids": ["type": "array", "items": ["type": "string"], "description": "Ids shown in brackets by agentshift_setup_check, or just \"all\"."],
                          "put_back": ["type": "boolean", "description": "Undo earlier fixes instead."],
                          "ignore": ["type": "boolean", "description": "True stops listing these as problems, for when the user doesn’t care about them. False lists them again."]], required: ["ids"]),
        tool("agentshift_slowdowns", "See what agents on this Mac waited for lately: tests, builds, fixed waits and so on, which steps take the most time in each project, and what is worth fixing. Use this when the user asks what slows agents down or how to make them faster. The first time can take a minute.",
             properties: ["days": ["type": "integer", "minimum": 1, "maximum": 90, "description": "How far back to look. 30 if left out. Use a small number to see whether a change helped."],
                          "project": ["type": "string", "description": "Only this project."]], readOnly: true),
        tool("agentshift_update", "Look for a new version of AgentShift, and install it if there is one. Do this when the user asks to update AgentShift."),
        tool("agentshift_log", "See what AgentShift has done: shifts, closed apps, cleanups and changed settings.", properties: ["limit": ["type": "integer", "minimum": 1, "maximum": 200]], readOnly: true),
    ]

    static func tool(_ name: String, _ description: String, properties: [String: Any] = [:], required: [String] = [], readOnly: Bool = false, destructive: Bool = false) -> [String: Any] {
        ["name": name, "description": description,
         "inputSchema": ["type": "object", "properties": properties, "required": required, "additionalProperties": false] as [String: Any],
         "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive, "openWorldHint": false]]
    }

    /// Sent to every agent, so it stays short. It comes first, because agents skip advice at the end.
    var heavyJobs: String {
        guard remote.modes.preferences().takeTurns else { return "" }
        let tool = Setup.quote(AppLocation.command(home: remote.paths.home))
        return "Several agents share this Mac, and typechecks, builds and unit tests that run at the same time make each other up to 5 times slower. So put \(tool) run -- in front of every typecheck, lint, build, compile or unit test command, even a single one, as in: \(tool) run -- pnpm typecheck. The command behaves exactly the same and starts right away when there’s room. Leave it off for dev servers, browser tests and quick commands.\n\n"
    }

    var instructions: String {
        heavyJobs + "AgentShift hands this Mac to agents for a shift, then gives it back. The user can ask for anything the app does: turn a shift on or off, choose which apps close, change settings, clean up, check or fix how this Mac is set up, and see what slows agents down. When they ask, do it and say what changed. Don’t start or end a shift, change settings or clean up unless they ask, because it affects the whole Mac."
    }

    /// T3 Code remembers what a server says about itself for hours. After an update or a changed setting, this makes it ask again.
    func changeNotice() -> [String: Any]? {
        let tools = (try? JSONSerialization.data(withJSONObject: Self.tools, options: .sortedKeys)) ?? Data()
        let now = SHA256.hash(data: tools + Data(instructions.utf8)).map { String(format: "%02x", $0) }.joined()
        let store = Store(paths: remote.paths), file = "announced.json"
        guard ((try? store.load([String].self, from: file)) ?? nil) != [now] else { return nil }
        // If this can't be saved, saying it every time would make T3 Code ask again and again.
        guard (try? store.save([now], to: file)) != nil else { return nil }
        return ["jsonrpc": "2.0", "method": "notifications/tools/list_changed"]
    }

    public func run() async {
        func send(_ message: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return }
            FileHandle.standardOutput.write(data + Data([0x0A]))
        }
        while let line = readLine(strippingNewline: true) {
            guard let request = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            guard let response = await respond(to: request) else { continue }
            send(response)
            if (request["method"] as? String)?.hasPrefix("tools/") == true, let notice = changeNotice() { send(notice) }
        }
    }

    public func respond(to request: [String: Any]) async -> [String: Any]? {
        // Messages without an id are notifications and get no answer.
        guard let id = request["id"], let method = request["method"] as? String else { return nil }
        let params = request["params"] as? [String: Any] ?? [:]
        func reply(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
        switch method {
        case "initialize":
            return reply(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": ["listChanged": true]],
                          "serverInfo": ["name": "agentshift", "version": AgentShift.version],
                          "instructions": instructions])
        case "ping": return reply([:])
        case "tools/list": return reply(["tools": Self.tools])
        case "tools/call":
            do {
                let text = try await call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
                return reply(["content": [["type": "text", "text": text]]])
            } catch { return reply(["content": [["type": "text", "text": error.localizedDescription]], "isError": true]) }
        default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]]
        }
    }

    func call(_ name: String, _ arguments: [String: Any]) async throws -> String {
        let ids = arguments["ids"] as? [String] ?? []
        switch name {
        case "agentshift_status": return String(decoding: try Store.encoder.encode(await remote.status()), as: UTF8.self)
        case "agentshift_preview": return await remote.planText()
        case "agentshift_start": return try await remote.start()
        case "agentshift_end": return try await remote.end()
        case "agentshift_set_app":
            guard let choice = Remote.Choice(rawValue: arguments["choice"] as? String ?? "") else { throw AgentShiftError("The choice can be close, keep or automatic.") }
            return try await remote.choose(choice, for: arguments["app"] as? String ?? "")
        case "agentshift_settings": return remote.settingsText()
        case "agentshift_change_settings": return try remote.change(arguments)
        case "agentshift_scan":
            if let explain = arguments["explain"] as? [String], !explain.isEmpty { return try remote.explain(explain) }
            return Remote.text(await CleanupScanner(paths: remote.paths, preferences: remote.modes.preferences()).scan())
        case "agentshift_clean": return try await remote.clean(Set(ids), confirmed: arguments["user_agreed"] as? Bool ?? false)
        case "agentshift_setup_check": return Remote.text(await Setup(paths: remote.paths).checks(preferences: remote.modes.preferences()))
        case "agentshift_fix":
            if let ignore = arguments["ignore"] as? Bool { return try await remote.ignore(ids, ignore) }
            return arguments["put_back"] as? Bool == true ? try remote.putBack(ids) : try await remote.fix(ids)
        case "agentshift_slowdowns": return try remote.slowdowns(days: arguments["days"] as? Int ?? Slowdowns.days, project: arguments["project"] as? String)
        case "agentshift_update": return try await remote.update()
        case "agentshift_log": return remote.logText(arguments["limit"] as? Int ?? 30)
        default: throw AgentShiftError("AgentShift has no tool called \(name).")
        }
    }
}
