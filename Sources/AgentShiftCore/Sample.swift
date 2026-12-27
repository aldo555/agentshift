#if DEBUG
import Foundation

/// An invented Mac, so pictures of the app never show anyone's real apps or projects.
/// Debug builds only: AGENTSHIFT_SAMPLE=yours or AGENTSHIFT_SAMPLE=shift.
public enum Sample {
    static let setting = ProcessInfo.processInfo.environment["AGENTSHIFT_SAMPLE"]
    public static var isOn: Bool { setting != nil }
    public static var isOnShift: Bool { setting == "shift" }
    public static let name = "Otto"

    private static let gb = 1_000_000_000.0
    private static func ago(_ hours: Double) -> Date { Date().addingTimeInterval(-hours * 3600) }

    private static let closing: [(name: String, path: String, memory: Double, processor: Double)] = [
        ("Safari", "/System/Cryptexes/App/System/Applications/Safari.app", 3.4, 38), ("Photos", "/System/Applications/Photos.app", 1.6, 55), ("Music", "/System/Applications/Music.app", 0.9, 12),
        ("Mail", "/System/Applications/Mail.app", 0.8, 6), ("Messages", "/System/Applications/Messages.app", 0.6, 3), ("Maps", "/System/Applications/Maps.app", 0.7, 9),
        ("Calendar", "/System/Applications/Calendar.app", 0.3, 1), ("Podcasts", "/System/Applications/Podcasts.app", 0.4, 4), ("News", "/System/Applications/News.app", 0.5, 5),
    ]

    public static func plan(t3Code: String) -> [PlannedApp] {
        func app(_ name: String, _ path: String, _ memory: Double) -> RunningApp {
            RunningApp(path: path, bundleID: "sample." + name, name: name, pids: [], hasWindows: true, memory: Int64(memory * gb))
        }
        let close = isOnShift ? [] : closing.map { PlannedApp(app: app($0.name, $0.path, $0.memory), advice: AppAdvice(choice: .close, reason: "Agents don’t need it"), choice: .close) }
        return close + [
            PlannedApp(app: app("T3 Code", t3Code, 1.1), advice: AppAdvice(choice: .keep, reason: "Runs your agents", locked: true), choice: .keep),
            PlannedApp(app: app("Terminal", "/System/Applications/Utilities/Terminal.app", 0.2), advice: AppAdvice(choice: .keep, reason: "Something is running inside it"), choice: .keep),
        ]
    }

    public static var session: AgentSession? {
        guard isOnShift else { return nil }
        var s = AgentSession(startedAt: ago(3.4), bootTime: ago(200))
        s.closed = closing.map { ClosedApp(bundleID: "sample." + $0.name, name: $0.name, path: $0.path, hidden: false, memory: Int64($0.memory * gb), cpuPercent: $0.processor) }
        s.paused = [PausedJob(pid: 1, started: ago(3), name: "photoanalysisd")]
        s.tally = ShiftTally(stopped: 3, stoppedMemory: Int64(1.3 * gb), diskCleaned: 0, photoPercent: 110, jobsBefore: 0, waitedBefore: 0)
        return s
    }

    public static var turns: Turns.Today {
        var t = Turns.Today()
        (t.jobs, t.waited, t.allJobs, t.allWaited) = (64, 21, 64, 21)
        return t
    }

    public static var snapshot: T3Snapshot {
        var s = T3Snapshot(state: .running)
        func agent(_ id: Int, _ title: String, _ project: String, _ hours: Double, needsYou: Bool = false, subagents: Int = 0) -> T3Agent {
            T3Agent(id: "\(id)", threadID: "\(id)", title: title, project: project, status: "running", startedAt: ago(hours), needsYou: needsYou, subagents: subagents, memory: Int64(0.6 * gb), cpuPercent: 40)
        }
        s.agents = [agent(1, "Fix the login redirect", "storefront", 0.2), agent(2, "Add dark mode to settings", "recipes-app", 0.6, subagents: 2), agent(3, "Why are the emails late?", "newsletter", 0.1, needsYou: true)]
        return s
    }

    public static var stats: MachineStats {
        var s = MachineStats()
        s.cpuPercent = isOnShift ? 34 : 41
        s.memoryTotal = 38_654_705_664
        s.memoryUsed = Int64(isOnShift ? 14.1 * 1_073_741_824 : 22.6 * 1_073_741_824)
        s.diskFree = Int64(214 * gb)
        s.diskTotal = Int64(994 * gb)
        return s
    }

    public static var cleanup: CleanupReport {
        let home = "/Users/otto/Projects/"
        func project(_ name: String, _ used: String, _ size: Double, _ safety: CleanupItem.Safety, blocked: String? = nil) -> CleanupItem {
            CleanupItem(id: "project:" + name, category: .projects, title: name, detail: used, bytes: Int64(size * gb), safety: safety, blocked: blocked,
                        action: .deleteBuildFolders(project: home + name, folders: ["node_modules", ".next"]), rebuild: Rebuild(steps: [.init(command: "pnpm install", folder: "", locked: true)]),
                        sizes: [Int64(size * 0.8 * gb), Int64(size * 0.2 * gb)])
        }
        func cache(_ id: String, _ title: String, _ detail: String, _ size: Double, _ safety: CleanupItem.Safety = .safe) -> CleanupItem {
            CleanupItem(id: "cache:" + id, category: .caches, title: title, detail: detail, bytes: Int64(size * gb), safety: safety, action: .emptyCache(id))
        }
        return CleanupReport(scannedAt: ago(0.05), items: [
            cache("xcode", "Xcode build files", "The next build makes these again", 21.4), cache("pnpm", "pnpm downloads", "Downloaded again when needed", 7.8),
            project("holiday-cards", "Last used 47 days ago", 2.6, .safe), cache("yarn", "Yarn downloads", "Downloaded again when needed", 2.1),
            project("storefront", "Used today", 5.2, .review, blocked: "T3 Code has this folder open"), project("recipes-app", "Last used 2 days ago", 3.9, .review),
            cache("playwright", "Playwright browsers", "Agents that test websites have to download these again", 0.9, .review),
        ], notes: [], warning: nil)
    }

    public static var checks: [SetupCheck] {
        [
            SetupCheck("sleep", .unattended, "Stays awake", .good, "It doesn’t fall asleep by itself."),
            SetupCheck("autorestart", .unattended, "Starts again after a power cut", .attention, "Agents can’t work until someone turns it on.", fix: .admin([], undo: [])),
            SetupCheck("startup", .unattended, "T3 Code opens by itself", .good, "It opens when you log in."),
            SetupCheck("tunnel", .reach, "T3 Connect is connected", .good, "You can reach your agents from anywhere."),
            SetupCheck("git", .agents, "Git is ready", .good, "Agents can commit and push."),
            SetupCheck("connected", .agents, "Agents can use AgentShift", .good, "Ask for a shift from any thread."),
        ]
    }

    public static var slowdowns: SlowdownReport {
        func wait(_ kind: WaitKind, _ hours: Double) -> SlowdownReport.Wait { .init(kind: kind, seconds: hours * 3600) }
        func step(_ name: String, _ project: String, _ runs: Int, _ usual: Double) -> SlowdownReport.Step { .init(name: name, project: project, runs: runs, usual: usual, seconds: Double(runs) * usual) }
        var r = SlowdownReport(madeAt: Date(), days: 30, agents: 412, thinking: 61 * 3600,
                               waits: [wait(.tests, 11.2), wait(.browser, 8.6), wait(.checks, 5.1), wait(.builds, 4.4), wait(.sleeping, 3.2), wait(.small, 1.4)],
                               steps: [step("pnpm test", "storefront", 310, 74), step("pnpm typecheck", "storefront", 540, 21), step("pnpm build", "recipes-app", 96, 88)])
        r.overlap = .init(timesLonger: 2.6, lost: 4.8 * 3600)
        r.sleeping = .init(count: 260, seconds: 3.2 * 3600, mostly: ["storefront"])
        return r
    }

    public static var activity: [ActivityEntry] {
        [ActivityEntry(kind: .agentMode, title: "Shift started", detail: "Closed 9 apps.")]
    }
}
#endif
