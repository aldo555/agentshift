import Foundation
import SQLite3
import Testing
@testable import AgentShiftCore

func temporaryPaths() throws -> Paths {
    let home = URL(filePath: Files.real(FileManager.default.temporaryDirectory.path)).appending(path: "agentshift-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    return Paths(home: home)
}

func write(_ text: String, _ path: String) throws {
    try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try text.write(toFile: path, atomically: true, encoding: .utf8)
}

final class FakeApps: AppControlling, @unchecked Sendable {
    var running: [RunningApp]
    var stubborn: Set<String> = []
    var unopenable: Set<String> = []
    var reopened: [ClosedApp] = []
    var unloaded: [String] = []
    /// Called just before an app quits, to simulate a crash or look at what was saved.
    var beforeQuit: ((RunningApp) -> Void)?
    init(_ running: [RunningApp]) { self.running = running }

    func runningApps(table: ProcessTable) async -> [RunningApp] { running }
    func isRunning(_ app: ClosedApp) async -> Bool { running.contains { $0.bundleID == app.bundleID } }
    func quit(_ app: RunningApp) async -> Bool {
        beforeQuit?(app)
        if stubborn.contains(app.bundleID) { return false }
        running.removeAll { $0.bundleID == app.bundleID }
        return true
    }
    func unload(_ job: LaunchJob) async -> Bool { unloaded.append(job.label); return true }
    func reopen(_ app: ClosedApp) async -> Bool {
        if unopenable.contains(app.bundleID) { return false }
        reopened.append(app)
        return true
    }
}

final class FakeTweaks: TweakStoring, @unchecked Sendable {
    var values: [String: String] = [:]
    func read(domain: String, key: String) -> String? { values[domain + key] }
    func write(domain: String, key: String, value: String?) { values[domain + key] = value }
}

func app(_ id: String, windows: Bool = false, job: LaunchJob? = nil, pid: Int32 = 500) -> RunningApp {
    RunningApp(path: "/Applications/\(id).app", bundleID: id, name: id, pids: [pid], hasWindows: windows, job: job)
}

struct ShellTests {
    /// Every shared thread is taken here, as on a Mac full of agents. An empty answer would make a folder in Git look deletable.
    @Test func neverLosesOutputOnABusyMac() {
        let stop = DispatchSemaphore(value: 0), busy = 600
        for i in 0..<busy { DispatchQueue.global(qos: i.isMultiple(of: 2) ? .utility : .default).async { stop.wait() } }
        defer { for _ in 0..<busy { stop.signal() } }
        for _ in 0..<5 { #expect(Shell.run("/bin/echo", ["hello"]).output == "hello\n") }
        #expect(Shell.run("/bin/sh", ["-c", "echo first; sleep 30 & exit 0"]).output == "first\n", "a program it left behind keeps the pipe open")
    }

    /// A Mac with three cores ran out of shared threads here and then waited forever.
    @Test func readsInParallelOnABusyMac() {
        let stop = DispatchSemaphore(value: 0), busy = 600
        for _ in 0..<busy { DispatchQueue.global().async { stop.wait() } }
        defer { for _ in 0..<busy { stop.signal() } }
        let finished = DispatchSemaphore(value: 0), lock = NSLock()
        nonisolated(unsafe) var seen: [Int] = []
        Thread { Parallel.each(Array(0..<200)) { n in lock.withLock { seen.append(n) } }; finished.signal() }.start()
        #expect(finished.wait(timeout: .now() + 10) == .success)
        #expect(lock.withLock { seen.sorted() } == Array(0..<200))
        Parallel.each([Int]()) { _ in Issue.record("nothing to do") }
    }
}

struct FormatTests {
    @Test func memoryMatchesTheLabelOnTheBox() {
        #expect(Format.memory(36 * 1024 * 1024 * 1024) == "36 GB")
        #expect(Format.bytes(494_384_795_648) == "494 GB")
        #expect(Format.bytes(999_999_999) == "1 GB")
        #expect(Format.bytes(0) == "0 bytes")
        #expect(Format.memory(1002 * 1024 * 1024) == "1 GB")
    }
}

struct ModeTests {
    let boot = Date(timeIntervalSince1970: 1_000_000)
    func switcher(_ paths: Paths, _ apps: FakeApps, _ tweaks: FakeTweaks = FakeTweaks(), boot: Date? = nil) -> ModeSwitcher {
        let time = boot ?? self.boot
        return ModeSwitcher(paths: paths, apps: apps, tweaks: tweaks, bootTime: { time }, readTable: { ProcessTable([]) })
    }

    @Test func closesThenReopensTheSameApps() async throws {
        let paths = try temporaryPaths()
        let apps = FakeApps([app("com.raycast.macos"), app("com.t3tools.t3code", windows: true), app("com.1password.1password"), app("com.tinyapp.DBngin")])
        let tweaks = FakeTweaks(), modes = switcher(paths, apps, tweaks)
        let on = try await modes.enterAgentMode()
        #expect(on.changed == ["com.raycast.macos"])
        #expect(apps.running.map(\.bundleID) == ["com.t3tools.t3code", "com.1password.1password", "com.tinyapp.DBngin"])
        #expect(modes.mode() == .agent)
        #expect(tweaks.values["com.apple.CrashReporterDialogType"] == "none")
        let off = try await modes.returnToNormal()
        #expect(off.changed == ["com.raycast.macos"])
        #expect(apps.reopened.map(\.bundleID) == ["com.raycast.macos"])
        #expect(modes.mode() == .normal)
        #expect(tweaks.values.isEmpty)
    }

    @Test func putsBackAPreferenceThatWasAlreadySet() async throws {
        let paths = try temporaryPaths(), tweaks = FakeTweaks()
        tweaks.values["com.apple.CrashReporterDialogType"] = "developer"
        let modes = switcher(paths, FakeApps([]), tweaks)
        _ = try await modes.enterAgentMode()
        _ = try await modes.enterAgentMode()
        _ = try await modes.returnToNormal()
        #expect(tweaks.values["com.apple.CrashReporterDialogType"] == "developer")
    }

    @Test func t3CodeCanNeverBeChosen() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("com.t3tools.t3code"), app(AgentShift.bundleID)])
        let modes = switcher(paths, apps)
        var p = Preferences()
        p.appChoices = ["com.t3tools.t3code": .close, AgentShift.bundleID: .close]
        try modes.save(p)
        #expect(try await modes.enterAgentMode().changed.isEmpty)
        #expect(apps.running.count == 2)
    }

    @Test func respectsChoices() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("com.raycast.macos"), app("com.1password.1password")])
        let modes = switcher(paths, apps)
        var p = Preferences()
        p.appChoices = ["com.raycast.macos": .keep, "com.1password.1password": .close]
        try modes.save(p)
        #expect(try await modes.enterAgentMode().changed == ["com.1password.1password"])
    }

    @Test func anAppThatWontQuitIsReportedAndNotReopened() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("a"), app("b")])
        apps.stubborn = ["a"]
        let modes = switcher(paths, apps)
        let r = try await modes.enterAgentMode()
        #expect(r.changed == ["b"] && r.problems == ["a"])
        #expect(try modes.session()?.closed.map(\.bundleID) == ["b"])
    }

    @Test func theAppIsSavedBeforeItIsClosed() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("a")])
        let modes = switcher(paths, apps)
        var saved: [String]?
        apps.beforeQuit = { _ in saved = (try? modes.session())??.closed.map(\.bundleID) }
        _ = try await modes.enterAgentMode()
        #expect(saved == ["a"])
    }

    @Test func aCrashHalfwayCanBeFinishedOrUndone() async throws {
        let paths = try temporaryPaths()
        let half = AgentSession(startedAt: Date(), bootTime: boot, closed: [ClosedApp(bundleID: "a", name: "a", path: "/Applications/a.app", hidden: true)])
        try Store(paths: paths).save(half, to: ModeSwitcher.sessionFile)
        let apps = FakeApps([app("b")]), modes = switcher(paths, apps)
        #expect(modes.startupAction() == .resumeAgentMode)
        _ = try await modes.enterAgentMode()
        #expect(try modes.session()?.closed.map(\.bundleID) == ["a", "b"])
        _ = try await modes.returnToNormal()
        #expect(Set(apps.reopened.map(\.bundleID)) == ["a", "b"])
    }

    @Test func aRestartGoesBackToNormalUnlessYouChoseOtherwise() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("a", job: LaunchJob(label: "a.job", plist: "/tmp/none.plist", restartsItself: true))])
        _ = try await switcher(paths, apps).enterAgentMode()
        #expect(apps.unloaded == ["a.job"])
        #expect(switcher(paths, apps).startupAction() == .none)
        let later = switcher(paths, apps, boot: boot.addingTimeInterval(5000))
        #expect(later.startupAction() == .returnToNormal)
        var p = later.preferences()
        p.staysInAgentModeAfterRestart = true
        try later.save(p)
        #expect(later.startupAction() == .resumeAgentMode)
        try later.noteRestart()
        #expect(try later.session()?.closed.first?.jobUnloaded == false)
        #expect(later.startupAction() == .none)
    }

    @Test func aDamagedSessionIsNeverOverwritten() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("a")])
        try write("{ damaged", paths.support.path + "/" + ModeSwitcher.sessionFile)
        await #expect(throws: (any Error).self) { try await switcher(paths, apps).enterAgentMode() }
        #expect(apps.running.count == 1)
    }

    @Test func onlyOneChangeAtATime() async throws {
        let paths = try temporaryPaths()
        let lock = try #require(try Store(paths: paths).lock())
        await #expect(throws: AgentShiftError.self) { try await switcher(paths, FakeApps([])).enterAgentMode() }
        lock.release()
        _ = try await switcher(paths, FakeApps([])).enterAgentMode()
    }

    @Test func anAppThatWontReopenIsReported() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("a"), app("b")])
        let modes = switcher(paths, apps)
        _ = try await modes.enterAgentMode()
        apps.unopenable = ["a"]
        let r = try await modes.returnToNormal()
        #expect(r.changed == ["b"] && r.problems == ["a"])
        #expect(modes.mode() == .normal)
    }

    @Test func oneAppCanComeBackEarly() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([app("a"), app("b")])
        let modes = switcher(paths, apps)
        _ = try await modes.enterAgentMode()
        #expect(try await modes.reopen("a"))
        #expect(try modes.session()?.closed.map(\.bundleID) == ["b"])
        #expect(modes.mode() == .agent)
    }

    @Test func terminalsStayOpenWhileSomethingRuns() {
        let terminal = app("com.apple.Terminal", windows: true, pid: 10)
        let shell = ProcInfo(pid: 11, parent: 10, path: "/bin/zsh")
        #expect(AppPolicy.advice(for: terminal, table: ProcessTable([ProcInfo(pid: 10, parent: 1, path: "/Applications/com.apple.Terminal.app/Contents/MacOS/T"), shell])).choice == .close)
        let busy = ProcessTable([ProcInfo(pid: 10, parent: 1, path: "/x"), shell, ProcInfo(pid: 12, parent: 11, path: "/usr/local/bin/node")])
        #expect(AppPolicy.advice(for: terminal, table: busy).choice == .keep)
    }

    @Test func helpersBelongToTheirApp() {
        #expect(SystemApps.outerApp("/Applications/lghub.app/Contents/Helpers/agent.app") == "/Applications/lghub.app")
        #expect(SystemApps.outerApp("/Applications/lghub.app") == "/Applications/lghub.app")
        #expect(!SystemApps.isUserApp("/System/Library/CoreServices/Dock.app", regular: false))
        #expect(!SystemApps.isUserApp("/System/Applications/Weather.app", regular: false))
        #expect(SystemApps.isUserApp("/System/Applications/Music.app", regular: true))
    }

    @Test func olderPreferenceFilesStillLoad() throws {
        let p = try JSONDecoder().decode(Preferences.self, from: Data(#"{"keepAwake":false}"#.utf8))
        #expect(p.keepAwake == false && p.staleProjectDays == 30)
    }
}

struct LeftoverTests {
    let old = Date(timeIntervalSinceNow: -7200)
    func context(_ list: [ProcInfo], folders: [String] = [], jobs: Set<Int32> = [], state: T3Snapshot.State = .running) -> UsageContext {
        var t3 = T3Snapshot(state: state)
        t3.activeFolders = folders
        return UsageContext(t3: t3, table: ProcessTable(list), jobPIDs: jobs)
    }
    func node(_ pid: Int32, parent: Int32 = 1, _ args: [String], cwd: String = "/tmp/p", started: Date? = nil) -> ProcInfo {
        ProcInfo(pid: pid, parent: parent, started: started ?? old, path: "/usr/local/bin/node", arguments: ["node"] + args, cwd: cwd)
    }
    func kinds(_ c: UsageContext) -> [String] { Leftovers.find(c, home: "/Users/me").map(\.kind.rawValue) }

    @Test func findsAnAbandonedDevServer() {
        #expect(kinds(context([node(9, ["/tmp/p/node_modules/.bin/next", "dev"])])) == ["Dev server"])
    }
    @Test func looksInsideAWrapperShell() {
        #expect(kinds(context([ProcInfo(pid: 8, parent: 1, started: old, path: "/bin/sh", arguments: ["sh", "-c", "x"]), node(9, parent: 8, ["vite"])])) == ["Dev server"])
    }
    @Test func ignoresAnythingWithALivingParent() {
        #expect(kinds(context([ProcInfo(pid: 5, parent: 1, started: old, path: "/Applications/T3 Code.app/Contents/MacOS/T3 Code"), node(9, parent: 5, ["vite"])])).isEmpty)
    }
    @Test func namesTheProgramButNeverItsKeys() {
        #expect(Leftovers.program(node(9, ["--token=secret", "/x/server.js", "--key", "secret"])) == "node server.js")
        #expect(Leftovers.program(ProcInfo(pid: 9, parent: 1, started: old, path: "/x/claude", arguments: ["claude", "secret"])) == "claude")
    }
    @Test func neverTakesAnAppForItsPlugins() {
        let app = "/Applications/Elgato Stream Deck.app/Contents/MacOS/Stream Deck"
        let deck = [ProcInfo(pid: 5, parent: 1, started: old, path: app, arguments: [app]), node(9, parent: 5, ["/x/recipemanager.js", "--mcp"]), node(10, parent: 5, ["vite"])]
        #expect(kinds(context(deck)).isEmpty)
        let test = "/x/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
        #expect(kinds(context([ProcInfo(pid: 5, parent: 1, started: old, path: test, arguments: [test, "--headless=new"])])) == ["Automated browser"])
    }
    @Test func ignoresNewJobsT3HelpersAndUnknownPrograms() {
        #expect(kinds(context([node(9, ["vite"], started: Date())])).isEmpty)
        #expect(kinds(context([node(9, ["vite"])], jobs: [9])).isEmpty)
        #expect(kinds(context([node(9, ["/Users/me/.t3/tools/agent-device/daemon.js", "serve"])])).isEmpty)
        #expect(kinds(context([node(9, ["/tmp/p/backup.js"])])).isEmpty)
        #expect(kinds(context([ProcInfo(pid: 9, parent: 1, started: old, path: "/opt/homebrew/bin/postgres", arguments: ["postgres"])])).isEmpty)
    }
    @Test func recognisesAgentsBrowsersAndMCP() {
        #expect(kinds(context([ProcInfo(pid: 9, parent: 1, started: old, path: "/Users/me/.local/bin/claude", arguments: ["claude"])])) == ["Agent that lost its parent"])
        #expect(kinds(context([ProcInfo(pid: 9, parent: 1, started: old, path: "/x/chrome-headless-shell", arguments: ["c", "--headless"])])) == ["Automated browser"])
        #expect(kinds(context([node(9, ["/x/some-mcp/index.js"])])) == ["MCP server"])
    }
    @Test func cleaningIsBlockedWhenAnAgentMovesIn() throws {
        let paths = try temporaryPaths(), cleaner = Cleaner(paths: paths)
        let p = node(9, ["vite"], cwd: paths.home.path)
        let item = CleanupItem(id: "x", category: .processes, title: "", detail: "", bytes: 0, safety: .safe, action: .stop(ProcRef(pid: 9, started: p.started)))
        #expect(cleaner.blocker(item, context([p])) == nil)
        #expect(cleaner.blocker(item, context([p], folders: [paths.home.path])) == "T3 Code has this folder open")
        #expect(cleaner.blocker(item, context([p], state: .unreadable("x"))) != nil)
        #expect(cleaner.blocker(item, context([node(9, ["vite"], started: old.addingTimeInterval(60))])) == "It already stopped")
    }
}

struct CleanupTests: Sendable {
    func item(_ action: CleanupItem.Action) -> CleanupItem {
        CleanupItem(id: "x", category: .projects, title: "x", detail: "", bytes: 1, safety: .safe, action: action)
    }
    @Sendable func idle() -> UsageContext { UsageContext(t3: T3Snapshot(state: .notRunning), table: ProcessTable([])) }

    @Test func findsOnlyFoldersThatCanBeRebuilt() throws {
        let root = try temporaryPaths().home.path
        try write("{}", root + "/package.json")
        try write("x", root + "/node_modules/a/index.js")
        try write("x", root + "/node_modules/a/node_modules/b/index.js")
        try write("{}", root + "/apps/web/package.json")
        try write("x", root + "/apps/web/.next/x")
        try write("x", root + "/notes/target/keep.txt")
        try write("x", root + "/orphan/node_modules/x.js")
        #expect(Set(CleanupScanner.findBuildFolders(in: root)) == [root + "/node_modules", root + "/apps/web/.next"])
    }

    @Test func neverOffersCommittedFolders() throws {
        let root = try temporaryPaths().home.path
        try write("{}", root + "/package.json")
        try write("x", root + "/node_modules/a.js")
        #expect(CleanupScanner.git(["init", "-q"], in: root).ok)
        #expect(CleanupScanner.findBuildFolders(in: root).count == 1)
        #expect(CleanupScanner.git(["add", "-f", "."], in: root).ok)
        #expect(CleanupScanner.findBuildFolders(in: root).isEmpty)
    }

    @Test func deletesDependenciesAndNothingElse() async throws {
        let paths = try temporaryPaths(), root = paths.home.path + "/p", outside = paths.home.path + "/outside"
        try write("{}", root + "/package.json")
        try write("source", root + "/src/index.ts")
        try write("important", outside + "/file")
        try write("x", root + "/node_modules/a.js")
        try FileManager.default.createSymbolicLink(atPath: root + "/node_modules/link", withDestinationPath: outside)
        let r = try await Cleaner(paths: paths, context: idle).clean([item(.deleteBuildFolders(project: root, folders: [root + "/node_modules"]))])
        #expect(r.cleaned.count == 1)
        #expect(!FileManager.default.fileExists(atPath: root + "/node_modules"))
        #expect(FileManager.default.fileExists(atPath: root + "/src/index.ts"))
        #expect(FileManager.default.fileExists(atPath: outside + "/file"))
    }

    @Test func refusesATamperedList() async throws {
        let paths = try temporaryPaths(), root = paths.home.path + "/p"
        try write("{}", root + "/package.json")
        try write("x", root + "/src/a")
        try write("x", paths.home.path + "/other/node_modules/a")
        try write("{}", paths.home.path + "/other/package.json")
        try FileManager.default.createSymbolicLink(atPath: root + "/node_modules", withDestinationPath: paths.home.path + "/other/node_modules")
        try write("x", paths.home.path + "/Documents/a")
        let cleaner = Cleaner(paths: paths, context: idle)
        let r = try await cleaner.clean([
            item(.deleteBuildFolders(project: root, folders: [root + "/src"])),
            item(.deleteBuildFolders(project: root, folders: [paths.home.path + "/other/node_modules"])),
            item(.emptyCache("Documents")), item(.emptyCache("../..")),
        ])
        #expect(r.cleaned.isEmpty)
        _ = try await cleaner.clean([item(.deleteBuildFolders(project: root, folders: [root + "/node_modules"]))])
        for f in ["/p/src/a", "/other/node_modules/a", "/Documents/a"] { #expect(FileManager.default.fileExists(atPath: paths.home.path + f)) }
    }

    @Test func leavesProjectsInUseAlone() async throws {
        let paths = try temporaryPaths(), root = paths.home.path + "/p"
        try write("{}", root + "/package.json")
        try write("x", root + "/node_modules/a.js")
        let target = item(.deleteBuildFolders(project: root, folders: [root + "/node_modules"]))
        var open = T3Snapshot(state: .running)
        open.activeFolders = [root + "/apps"]
        let busy = [
            UsageContext(t3: open, table: ProcessTable([])),
            UsageContext(t3: T3Snapshot(state: .unreadable("x")), table: ProcessTable([])),
            UsageContext(t3: T3Snapshot(state: .running), table: ProcessTable([ProcInfo(pid: 5, parent: 2, path: "/bin/zsh", cwd: root + "/src")])),
            UsageContext(t3: T3Snapshot(state: .running), table: ProcessTable([ProcInfo(pid: 5, parent: 2, path: "/usr/bin/node", arguments: ["node", root + "/x.js"], cwd: "/")])),
        ]
        for context in busy {
            let r = try await Cleaner(paths: paths, context: { context }).clean([target])
            #expect(r.cleaned.isEmpty && r.skipped.count == 1)
        }
        #expect(FileManager.default.fileExists(atPath: root + "/node_modules/a.js"))
    }

    @Test func emptiesACacheButKeepsItsFolder() async throws {
        let paths = try temporaryPaths(), cache = paths.home.path + "/Library/Caches/Yarn"
        try write("x", cache + "/v6/a")
        let running = UsageContext(t3: T3Snapshot(state: .running), table: ProcessTable([ProcInfo(pid: 5, parent: 2, path: "/usr/bin/node", arguments: ["node", "/x/yarn.js", "install"])]))
        #expect(try await Cleaner(paths: paths, context: { running }).clean([item(.emptyCache("Library/Caches/Yarn"))]).skipped.count == 1)
        #expect(try await Cleaner(paths: paths, context: idle).clean([item(.emptyCache("Library/Caches/Yarn"))]).cleaned.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cache).isEmpty)
    }

    @Test func worktreesWithAnythingToLoseAreKept() throws {
        let base = try temporaryPaths().home.path, repo = base + "/repo", tree = base + "/tree"
        func git(_ a: String..., in f: String) { #expect(CleanupScanner.git(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"] + a, in: f).ok, "\(a)") }
        try write(".env.local\nnode_modules\n", repo + "/.gitignore")
        git("init", "-q", "-b", "main", in: repo)
        git("add", ".", in: repo)
        git("commit", "-qm", "1", in: repo)
        git("init", "-q", "--bare", base + "/remote.git", in: base)
        git("remote", "add", "origin", base + "/remote.git", in: repo)
        git("worktree", "add", "-q", "-b", "feature", tree, in: repo)
        #expect(CleanupScanner.worktreeProblem(tree) == "It has commits that aren’t pushed")
        git("push", "-q", "origin", "feature", in: tree)
        #expect(CleanupScanner.worktreeProblem(tree) == nil)
        try write("x", tree + "/node_modules/a")
        #expect(CleanupScanner.worktreeProblem(tree) == nil)
        try write("SECRET", tree + "/.env.local")
        #expect(CleanupScanner.worktreeProblem(tree) == "It has a file git ignores: .env.local")
        try FileManager.default.removeItem(atPath: tree + "/.env.local")
        try write("x", tree + "/new.txt")
        #expect(CleanupScanner.worktreeProblem(tree) == "It has uncommitted changes")
    }

    @Test func hardLinksCountOnce() throws {
        let root = try temporaryPaths().home.path
        try write(String(repeating: "x", count: 1_000_000), root + "/a")
        let one = Files.size(root)
        try FileManager.default.linkItem(atPath: root + "/a", toPath: root + "/b")
        #expect(one >= 1_000_000 && Files.size(root) == one)
    }

    @Test func pathsCompareByRealLocation() throws {
        let root = try temporaryPaths().home.path
        try write("x", root + "/Projects/a")
        #expect(Files.real(root + "/projects") == root + "/Projects" || !FileManager.default.fileExists(atPath: root + "/projects"))
        #expect(Files.contains("/a/b", "/a/b/c") && !Files.contains("/a/b", "/a/bc"))
    }

    @Test func namesSimulatorSystems() { #expect(CleanupScanner.osName("com.apple.CoreSimulator.SimRuntime.iOS-27-1") == "iOS 27.1") }
}

struct T3Tests {
    func database(_ paths: Paths, _ sql: String) throws {
        try FileManager.default.createDirectory(at: paths.t3Data, withIntermediateDirectories: true)
        var db: OpaquePointer?
        #expect(sqlite3_open(paths.t3Data.appending(path: "statev2.sqlite").path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
    }
    func runtime(_ paths: Paths, pid: Int32) throws { try write(#"{"pid":\#(pid),"serverVersion":"1","connectTunnel":{"pid":\#(pid)}}"#, paths.t3Data.path + "/server-runtime.json") }

    let schema = """
        CREATE TABLE orchestration_v2_projection_runs(run_id,thread_id,status,requested_at,payload_json,provider_instance_id);
        CREATE TABLE orchestration_v2_projection_threads(thread_id,project_id,title,payload_json,updated_at);
        CREATE TABLE projection_projects(project_id,title,workspace_root,deleted_at);
        CREATE TABLE orchestration_v2_projection_runtime_requests(thread_id,status);
        CREATE TABLE orchestration_v2_projection_subagents(thread_id,status);
        CREATE TABLE orchestration_v2_projection_provider_sessions(status,payload_json);
        INSERT INTO projection_projects VALUES('p','Shop','/tmp/shop',NULL),('d','Gone','/tmp/gone','2026');
        INSERT INTO orchestration_v2_projection_threads VALUES('t','p','Fix cart','{"worktreePath":"/tmp/wt"}','2026-12-01T10:00:00.000Z'),('u','p','Done','{}','2026-12-02T10:00:00.000Z');
        INSERT INTO orchestration_v2_projection_runs VALUES('r','t','running','2026-12-01T10:00:00.000Z','{"modelSelection":{"model":"m"}}','claude'),('s','u','completed','2026','{}','claude');
        INSERT INTO orchestration_v2_projection_runtime_requests VALUES('t','pending');
        INSERT INTO orchestration_v2_projection_provider_sessions VALUES('ready','{"cwd":"/tmp/idle"}'),('stopped','{"cwd":"/tmp/old"}');
        """

    @Test func readsWorkingAgents() throws {
        let paths = try temporaryPaths()
        try database(paths, schema)
        try runtime(paths, pid: getpid())
        let s = T3Code(paths: paths).snapshot()
        #expect(s.state == .running && s.tunnelConnected && s.mayBeBusy)
        let a = try #require(s.agents.first)
        #expect(s.agents.count == 1 && a.title == "Fix cart" && a.project == "Shop" && a.model == "m" && a.folder == "/tmp/wt" && a.needsYou)
        #expect(Set(s.activeFolders) == ["/tmp/idle", "/tmp/wt"])
        #expect(s.projects.map(\.title) == ["Shop"])
        #expect(s.projects.first?.lastActivity == Dates.parse("2026-12-02T10:00:00.000Z"))
    }

    @Test func aCrashedT3CodeHasNoAgents() throws {
        let paths = try temporaryPaths()
        try database(paths, schema)
        try runtime(paths, pid: 99_999_999)
        let s = T3Code(paths: paths).snapshot()
        #expect(s.state == .notRunning && s.agents.isEmpty && s.activeFolders.isEmpty && s.projects.count == 1)
    }

    @Test func aChangedDatabaseCountsAsBusy() throws {
        let paths = try temporaryPaths()
        try database(paths, "CREATE TABLE something(x);")
        try runtime(paths, pid: getpid())
        let s = T3Code(paths: paths).snapshot()
        guard case .unreadable = s.state else { Issue.record("expected unreadable"); return }
        #expect(s.mayBeBusy)
        #expect(UsageContext(t3: s, table: ProcessTable([])).use(of: "/tmp/anything") != nil)
    }

    @Test func missingT3Code() throws { #expect(T3Code(paths: try temporaryPaths()).snapshot().state == .notInstalled) }
}

struct TuningTests {
    static let photos = "/System/Library/PrivateFrameworks/MediaAnalysis.framework/Versions/A/mediaanalysisd"
    let start = Date(timeIntervalSince1970: 1_000_000)
    func table(_ cpu: Double, at seconds: Double, started: Date? = nil, path: String = photos) -> ProcessTable {
        ProcessTable([ProcInfo(pid: 77, parent: 1, started: started ?? start, path: path, cpuSeconds: cpu)], takenAt: start.addingTimeInterval(seconds))
    }
    final class Signals: @unchecked Sendable { var sent: [[Int32]] = [] }

    @Test func pausesOnlyBusyKnownJobs() {
        #expect(BackgroundJobs.busy(table(20, at: 110), before: table(0, at: 100)).map(\.job.pid) == [77])
        #expect(BackgroundJobs.busy(table(1, at: 110), before: table(0, at: 100)).isEmpty)
        #expect(BackgroundJobs.busy(table(20, at: 110, path: "/usr/bin/swift"), before: table(0, at: 100, path: "/usr/bin/swift")).isEmpty)
        #expect(BackgroundJobs.busy(table(20, at: 110), before: table(0, at: 100, started: start.addingTimeInterval(-50))).isEmpty)
    }
    @Test func continuesWhatItPausedWhenTheShiftEnds() async throws {
        let paths = try temporaryPaths(), signals = Signals(), now = table(20, at: 110)
        let modes = ModeSwitcher(paths: paths, apps: FakeApps([]), tweaks: FakeTweaks(), readTable: { now }, signal: { signals.sent.append([$0, $1]); return true })
        try modes.pauseBusyJobs(now, before: table(0, at: 100))
        #expect(signals.sent.isEmpty, "never outside a shift")
        _ = try await modes.enterAgentMode()
        #expect(try modes.pauseBusyJobs(now, before: table(0, at: 100)) == ["Photo analysis"])
        #expect(try modes.session()?.paused?.map(\.pid) == [77])
        #expect(abs((try modes.session()?.pausedPercent ?? 0) - 200) < 0.01)
        _ = try await modes.returnToNormal()
        #expect(signals.sent == [[77, SIGSTOP], [77, SIGCONT]])
    }
    @Test func neverSignalsAReusedProcessNumber() async throws {
        let paths = try temporaryPaths(), signals = Signals(), other = table(0, at: 200, path: "/usr/bin/swift")
        let modes = ModeSwitcher(paths: paths, apps: FakeApps([]), tweaks: FakeTweaks(), readTable: { other }, signal: { signals.sent.append([$0, $1]); return true })
        _ = try await modes.enterAgentMode()
        try modes.pauseBusyJobs(table(20, at: 110), before: table(0, at: 100))
        try modes.continueJobs()
        #expect(signals.sent == [[77, SIGSTOP]])
        #expect(try modes.session()?.paused == nil)
    }
    @Test func pausingCanBeTurnedOff() async throws {
        let paths = try temporaryPaths(), signals = Signals()
        let modes = ModeSwitcher(paths: paths, apps: FakeApps([]), tweaks: FakeTweaks(), signal: { signals.sent.append([$0, $1]); return true })
        var p = Preferences(); p.pausePhotoAnalysis = false
        try modes.save(p)
        _ = try await modes.enterAgentMode()
        try modes.pauseBusyJobs(table(20, at: 110), before: table(0, at: 100))
        #expect(signals.sent.isEmpty)
    }
    @Test func onlyStopsLeftoversThatDoNothing() throws {
        var tidier = Tidier(paths: try temporaryPaths())
        func item(_ pid: Int32, _ safety: CleanupItem.Safety = .safe, blocked: String? = nil, started: Date? = nil) -> CleanupItem {
            CleanupItem(id: "p\(pid)", category: .processes, title: "", detail: "", bytes: 0, safety: safety, blocked: blocked, action: .stop(ProcRef(pid: pid, started: started ?? start)))
        }
        func context(_ busy: Double) -> UsageContext {
            UsageContext(t3: T3Snapshot(state: .running), table: ProcessTable((1...5).map { ProcInfo(pid: 100 + $0, parent: 1, started: start, path: "/usr/bin/node", cpuSeconds: $0 == 2 ? busy : 5) }))
        }
        let now = start.addingTimeInterval(7200), later = now.addingTimeInterval(600)
        let items = [item(101), item(102), item(103, .review), item(104, blocked: "in use"), item(105, started: later.addingTimeInterval(-900))]
        #expect(tidier.unused(items, context(5), now: now).isEmpty, "the first look only takes notes")
        #expect(!tidier.isDue(now.addingTimeInterval(60)) && tidier.isDue(later))
        #expect(tidier.unused(items, context(30), now: later).map(\.id) == ["p101"])
    }
    @Test func countsAnAppAndItsHelpersAsOne() {
        func t(_ cpu: Double, _ at: Double) -> ProcessTable {
            ProcessTable([ProcInfo(pid: 1, parent: 0, started: start, path: "/Applications/A.app/Contents/MacOS/A", cpuSeconds: cpu),
                          ProcInfo(pid: 2, parent: 1, started: start, path: "/Applications/A.app/Contents/Helpers/H.app/Contents/MacOS/H", cpuSeconds: cpu),
                          ProcInfo(pid: 3, parent: 0, started: start, path: "/usr/bin/idle", cpuSeconds: 0)], takenAt: start.addingTimeInterval(at))
        }
        let top = Busy.top(t(5, 10), before: t(0, 0))
        #expect(top.map(\.name) == ["A"] && top.first?.cpuPercent == 100)
    }
}

struct SetupTests {
    /// Stands in for sudo: checks the password and writes down what it was asked to run.
    func fakeSudo(_ paths: Paths) throws -> String {
        let tool = paths.home.path + "/sudo"
        try write("#!/bin/sh\nread pw\n[ \"$pw\" = right ] || { echo 'Sorry, try again.' >&2; exit 1; }\necho \"$@\" >> '\(paths.home.path)/ran'\n", tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool)
        return tool
    }
    @Test func fixesWithAPasswordAndPutsBack() throws {
        let paths = try temporaryPaths(), setup = Setup(paths: paths, sudo: try fakeSudo(paths))
        let checks = setup.powerChecks(["sleep": "5", "autorestart": "0", "displaysleep": "0"])
        #expect(throws: AgentShiftError.self) { try setup.applyAdmin(checks, password: Data("wrong".utf8)) }
        #expect(setup.undoList().isEmpty)
        try setup.applyAdmin(checks, password: Data("right".utf8))
        #expect(setup.undoList().map(\.id) == ["sleep", "autorestart", "display"])
        try setup.undo(setup.undoList(), password: Data("right".utf8))
        #expect(setup.undoList().isEmpty)
        let ran = try String(contentsOfFile: paths.home.path + "/ran", encoding: .utf8).split(separator: "\n")
        #expect(ran.count == 6 && ran[0] == "-S -k -p  -- /usr/bin/pmset -c sleep 0" && ran[3].hasSuffix("sleep 5") && ran[5].hasSuffix("displaysleep 0"))
        #expect(!ran.joined().contains("right"))
    }
    @Test func agentsGetACommandInsteadOfAskingInChat() {
        let text = Remote.needsPassword("fix", ["autorestart"])
        #expect(text.contains("never in chat") && text.contains("fix autorestart --password-stdin"))
    }
    @Test func readsPluggedInPowerSettings() {
        let p = Setup.parsePower("Battery Power:\n sleep 1\nAC Power:\n Sleep On Power Button 1\n autorestart          0\n sleep                0 (sleep prevented by x)\n")
        #expect(p["autorestart"] == "0" && p["Sleep On Power Button"] == "1")
        #expect(p["sleep"] != "1")
        #expect(Setup.parsePower("AC Power:\n sleep                0\n")["sleep"] == "0")
    }
    @Test func offersAFixOnlyWhenNeeded() throws {
        let checks = Setup(paths: try temporaryPaths()).powerChecks(["sleep": "0", "autorestart": "0", "lowpowermode": "0"])
        #expect(checks.map(\.id) == ["sleep", "autorestart"])
        #expect(checks[0].fix == nil)
        #expect(checks[1].fix == .admin([["/usr/bin/pmset", "-a", "autorestart", "1"]], undo: [["/usr/bin/pmset", "-a", "autorestart", "0"]]))
    }
    @Test func onlyKnownCommandsCanRunAsAdministrator() {
        #expect(Setup.isAllowed(["/usr/bin/pmset", "-a", "autorestart", "1"]))
        for bad in [["/bin/rm", "-rf", "/"], ["/usr/bin/pmset", "-a", "sleep", "0; rm -rf /"], ["/usr/bin/pmset", "-a", "hibernatemode", "1"], ["/usr/bin/defaults", "write", "x", "y", "-bool", "true"], []] {
            #expect(!Setup.isAllowed(bad))
        }
    }
    @Test func quotesForTheShell() {
        #expect(Setup.quote("a b'c") == "'a b'\\''c'")
        #expect(Setup.commandText([["/usr/bin/pmset", "-a", "sleep", "0"]]) == "sudo /usr/bin/pmset -a sleep 0")
    }
}

struct MCPTests {
    @Test func speaksTheProtocol() async throws {
        let server = MCPServer(remote: Remote(paths: try temporaryPaths()))
        let hello = try #require(await server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-03-26"]]))
        #expect((hello["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")
        #expect(await server.respond(to: ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        let list = try #require(await server.respond(to: ["jsonrpc": "2.0", "id": "a", "method": "tools/list"]))
        #expect(JSONSerialization.isValidJSONObject(list))
        #expect(((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])?.count == 14)
        #expect(await server.respond(to: ["jsonrpc": "2.0", "id": 2, "method": "nope"])?["error"] != nil)
    }
    func call(_ paths: Paths, _ tool: String, _ arguments: [String: Any] = [:]) async -> (text: String, failed: Bool) {
        let r = await MCPServer(remote: Remote(paths: paths)).respond(to: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]])
        let result = r?["result"] as? [String: Any]
        return ((result?["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? false)
    }
    @Test func agentsCanChangeEverySetting() async throws {
        let paths = try temporaryPaths()
        let r = await call(paths, "agentshift_change_settings", ["automatic_shifts": true, "automatic_after_minutes": 10, "keep_awake": false])
        #expect(!r.failed, "\(r.text)")
        let p = ModeSwitcher(paths: paths).preferences()
        #expect(p.autoAgentMode && p.autoAgentModeMinutes == 10 && !p.keepAwake && p.hideCrashDialogs)
        let list = await call(paths, "agentshift_settings").text
        #expect(list.contains("automatic_after_minutes: 10.") && list.contains("keep_awake: off."))
        for item in SettingsList.all { #expect(list.contains(item.name)) }
    }
    @Test func saysWhenAChangeHasNoEffectYet() async throws {
        let paths = try temporaryPaths()
        #expect(await call(paths, "agentshift_change_settings", ["low_space_gb": 25]).text.contains("Nothing uses it yet"))
        #expect(await !call(paths, "agentshift_change_settings", ["low_space_gb": 30, "clean_when_low": true]).text.contains("Nothing uses it yet"))
        #expect(await call(paths, "agentshift_change_settings", ["automatic_after_minutes": 5]).text.contains("automatic_shifts is off"))
    }
    @Test func answersWhatIsSlowingTheMacDown() {
        var m = MachineStats()
        m.diskFree = 100_000_000_000
        #expect(Remote.slowdowns(m, pressure: "normal", hot: false, lowGB: 20, busiest: []) == ["Nothing right now."])
        m.cpuPercent = 97; m.diskFree = 5_000_000_000
        let list = Remote.slowdowns(m, pressure: "high", hot: true, lowGB: 20, busiest: [Busy(name: "swift", cpuPercent: 900, memory: "1 GB")], cores: 14)
        #expect(list.count == 4 && list[2].contains("mostly with swift"))
    }
    @Test func aBadSettingChangesNothing() async throws {
        let paths = try temporaryPaths()
        for bad: [String: Any] in [["keep_awake": false, "nope": true], ["keep_awake": false, "low_space_gb": 0], ["keep_awake": false, "low_space_gb": true], ["keep_awake": 0], ["keep_awake": "maybe"], [:]] {
            #expect(await call(paths, "agentshift_change_settings", bad).failed, "\(bad)")
        }
        #expect(ModeSwitcher(paths: paths).preferences() == Preferences())
    }
    @Test func t3CodeStaysOpenWhateverAnAgentAsks() async throws {
        let paths = try temporaryPaths()
        #expect(await call(paths, "agentshift_set_app", ["app": "Finder", "choice": "quit"]).failed)
        #expect(await call(paths, "agentshift_set_app", ["app": "", "choice": "close"]).failed)
        #expect(await call(paths, "agentshift_set_app", ["app": "no such app 123", "choice": "close"]).failed)
        #expect(await call(paths, "agentshift_set_app", ["app": "io.github.aldo555.agentshift", "choice": "close"]).failed)
        #expect(ModeSwitcher(paths: paths).preferences().appChoices.isEmpty)
    }
    @Test func agentsCanOnlyCleanSafeItems() async throws {
        let paths = try temporaryPaths()
        let risky = CleanupItem(id: "sim", category: .simulators, title: "iPhone", detail: "", bytes: 1, safety: .review, action: .deleteSimulator("x"))
        try Store(paths: paths).save(CleanupReport(scannedAt: Date(), items: [risky], notes: []), to: CleanupScanner.reportFile)
        let server = MCPServer(remote: Remote(paths: paths))
        for ids in [["sim"], ["unknown"], []] {
            let r = await server.respond(to: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "agentshift_clean", "arguments": ["ids": ids]]])
            #expect((r?["result"] as? [String: Any])?["isError"] as? Bool == true)
        }
    }
}

@Suite struct TurnsTests {
    func turns(_ limit: Int) throws -> (Turns, Paths) {
        let home = FileManager.default.temporaryDirectory.appending(path: "agentshift-turns-\(UUID().uuidString)")
        let paths = Paths(home: home)
        try paths.ensureSupport()
        return (Turns(paths: paths, limit: limit), paths)
    }
    let job = Turns.Job(command: "tsc", pid: 1, startedAt: Date(timeIntervalSince1970: 1_800_000_000))

    @Test func fitsTheMac() {
        #expect(Turns.limit(fastCores: 10, memory: 38_654_705_664) == 4)
        #expect(Turns.limit(fastCores: 4, memory: 8_589_934_592) == 1)
        #expect(Turns.limit(fastCores: 4, memory: 17_179_869_184) == 2)
        #expect(Turns.limit(fastCores: 1, memory: 1) == 1)
    }

    @Test func onlyAsManyAsFit() throws {
        let (turns, _) = try turns(2)
        let a = turns.wait(job, memoryIsLow: { false }), b = turns.wait(job, memoryIsLow: { false })
        #expect(a.place != nil && b.place != nil && a.seconds == 0)
        #expect(turns.running().map(\.command) == ["tsc", "tsc"])
        var others = 0
        let late = turns.wait(job, longest: 0.5, memoryIsLow: { false }) { others = $0 }
        #expect(late.place == nil && late.seconds >= 0.5 && others == 2)
        close(a.place!)
        let next = turns.wait(job, longest: 0.5, memoryIsLow: { false })
        #expect(next.place != nil)
        close(b.place!); close(next.place!)
        // A program another test starts at this very moment holds the places a fraction of a millisecond longer.
        for _ in 0..<100 where !turns.running().isEmpty { usleep(10_000) }
        #expect(turns.running().isEmpty)
    }

    @Test func lowMemoryLetsOneRun() throws {
        let (turns, _) = try turns(4)
        let first = turns.wait(job, memoryIsLow: { true })
        #expect(first.place != nil)
        #expect(turns.wait(job, longest: 0.3, memoryIsLow: { true }).place == nil)
        close(first.place!)
    }

    @Test func aFolderItCannotUseNeverStopsAJob() {
        let turns = Turns(paths: Paths(home: URL(filePath: "/System/nowhere")), limit: 2)
        let r = turns.wait(job, memoryIsLow: { false })
        #expect(r.place == nil && r.seconds == 0)
    }

    @Test func countsPerDay() throws {
        let (turns, _) = try turns(2)
        try FileManager.default.createDirectory(at: turns.folder, withIntermediateDirectories: true)
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        turns.count(waited: false, now: day); turns.count(waited: true, now: day)
        #expect(turns.today(day).jobs == 2 && turns.today(day).waited == 1)
        #expect(turns.today(day.addingTimeInterval(90_000)).jobs == 0)
    }
}

@Suite struct AppLocationTests {
    @Test func theAppNeverRunsItselfAsTheCommand() {
        let app = "/Applications/AgentShift.app"
        #expect(AppLocation.tool(for: app + "/Contents/MacOS/AgentShift") == app + "/Contents/Helpers/agentshift")
        #expect(AppLocation.tool(for: app + "/Contents/Helpers/agentshift") == app + "/Contents/Helpers/agentshift")
        #expect(AppLocation.tool(for: "/x/.build/debug/agentshift") == "/x/.build/debug/agentshift")
        #expect(FirstRun.measure(tool: "/Applications/AgentShift.app/Contents/MacOS/AgentShift") == nil)
        #expect(FirstRun.measure(tool: "/x/.build/debug/AgentShiftApp") == nil)
    }
}

@Suite struct GuidedSetupTests {
    @Test func agentsGetNumberedSteps() {
        let check = SetupCheck("screen", .reach, "You can see its screen remotely", .attention, "Off.", fix: .guide(["Open Sharing.", "Turn it on."], open: .sharing))
        let text = Remote.text([check])
        #expect(text.contains("Only the user can do this one:\n        1. Open Sharing.\n        2. Turn it on."))
        #expect(!check.isAutomatic && !check.needsPassword)
    }

    @Test func installsAreCommandsForAgents() {
        let check = SetupCheck("tools", .agents, "Tools", .attention, "Missing.", fix: .install([["/opt/homebrew/bin/brew", "install", "imagemagick"]]))
        #expect(check.isAutomatic && !check.needsPassword && check.steps.isEmpty)
        #expect(Remote.text([check]).contains("Can be fixed by installing: /opt/homebrew/bin/brew install imagemagick"))
    }

    @Test func agentsAreToldAboutTurnsUnlessItsOff() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "agentshift-turns-\(UUID().uuidString)")
        let remote = Remote(paths: Paths(home: home)), server = MCPServer(remote: remote)
        let on = await server.respond(to: ["id": 1, "method": "initialize"])
        #expect("\(on ?? [:])".contains(" run -- pnpm typecheck"))
        _ = try remote.change(["take_turns": false])
        let off = await server.respond(to: ["id": 1, "method": "initialize"])
        #expect(!"\(off ?? [:])".contains(" run -- "))
    }

    @Test func saysOnceThatItsDescriptionChanged() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: "agentshift-turns-\(UUID().uuidString)")
        let remote = Remote(paths: Paths(home: home)), server = MCPServer(remote: remote)
        #expect(server.changeNotice()?["method"] as? String == "notifications/tools/list_changed")
        #expect(server.changeNotice() == nil)
        _ = try remote.change(["take_turns": false])
        #expect(server.changeNotice() != nil)
        #expect(MCPServer(remote: remote).changeNotice() == nil)
    }
}

@Suite struct RoomTests {
    @Test func saysWhetherAnotherAgentFits() {
        var m = MachineStats()
        m.memoryTotal = 36 << 30; m.memoryUsed = 15 << 30; m.cpuPercent = 17
        #expect(m.hasRoom)
        m.cpuPercent = 60
        #expect(!m.hasRoom)
        m.cpuPercent = 17; m.memoryUsed = 27 << 30
        #expect(!m.hasRoom)
    }

    @Test func onlyBlamesWhatReallyCausesIt() {
        var m = MachineStats()
        m.cpuPercent = 97
        func text(_ percent: Int) -> String { Remote.slowdowns(m, pressure: "normal", hot: false, lowGB: 20, busiest: [Busy(name: "Google Chrome", cpuPercent: percent, memory: "1 GB")], cores: 14)[0] }
        #expect(text(70) == "The processor is 97% busy.")
        #expect(text(700) == "The processor is 97% busy, mostly with Google Chrome.")
    }

    @Test func theAppGetsNoReasonWhenNothingIsSlow() {
        var m = MachineStats()
        m.cpuPercent = 10; m.diskFree = 500_000_000_000
        let table = ProcessTable.current(details: false)
        #expect(!Remote.strain(m, lowGB: 20, now: table, before: nil).contains(Remote.nothingSlow))
        m.diskFree = 5_000_000_000
        #expect(Remote.strain(m, lowGB: 20, now: table, before: nil).contains { $0.hasPrefix("Only 5 GB") })
    }
}

/// The short texts in the app that have to be right, because people decide by them.
@Suite struct SetupWordsTests {
    @Test func knowsWhetherAgentsCanUseIt() {
        func servers(_ server: [String: Any]) -> [String: Any] { ["mcpServers": ["mine": server]] }
        let path = "/Applications/AgentShift.app/Contents/Helpers/agentshift"
        #expect(Setup.isConnected(servers(["enabled": true, "transport": ["type": "stdio", "command": path, "args": ["mcp"]]])))
        #expect(Setup.isConnected(servers(["transport": ["command": path]])), "No “enabled” means on")
        #expect(!Setup.isConnected(servers(["enabled": false, "transport": ["command": path]])))
        #expect(!Setup.isConnected(servers(["transport": ["command": "/usr/local/bin/other"]])))
        #expect(!Setup.isConnected(servers(["transport": ["url": "https://example.com/agentshift"]])))
        #expect(!Setup.isConnected([:]) && !Setup.isConnected(nil) && !Setup.isConnected(["mcpServers": "odd"]))
    }

    @Test func namesWhatItInstalls() {
        #expect(Setup.packages([["brew", "install", "imagemagick"]]) == "imagemagick")
        #expect(Setup.packages([["brew", "install", "--quiet", "imagemagick", "jq"], ["python3", "-m", "pip", "install", "--user", "numpy"]]).contains("numpy"))
        #expect(!Setup.packages([["python3", "-m", "pip", "install", "--user", "numpy"]]).contains("-"))
    }

    @Test func everyAutomaticFixSaysWhatItDoes() {
        let fixes: [SetupCheck.Fix] = [.openAtLogin, .keepT3CodeRunning, .stopT3CodeNap, .turnOffConnectors(["/a/One", "/a/Two"]), .ownKey, .install([["brew", "install", "jq"]])]
        let texts = fixes.map { SetupCheck("x", .agents, "Title", .attention, "Detail", fix: $0).summary }
        #expect(Set(texts).count == fixes.count && texts.allSatisfy { $0.hasSuffix(".") && !$0.contains("Title") })
        #expect(texts[3].contains("One and Two") && texts[5] == "Installs jq.")
    }
}

@Suite struct ConnectorTests {
    let root: String, paths: Paths
    init() throws {
        paths = try temporaryPaths()
        root = paths.home.path + "/Projects/my.app"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }
    var project: T3Project { T3Project(id: "1", title: "My App", root: root, lastActivity: nil) }
    static let list = #"{"type":"attachment","attachment":{"type":"deferred_tools_delta","addedNames":["mcp__claude_ai_Linear__SaveIssue","mcp__claude_ai_Gmail__reply","Monitor"],"surfacedDefinitions":[{"name":"mcp__claude_ai_Claude_Docs__batch"}]}}"#
    static let call = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_01AbCdEfGhIjKlMnOpQrStUv","name":"mcp__claude_ai_Linear__SaveIssue","input":{}}]}}"#

    func agents(_ count: Int, folder: String, _ lines: String) throws {
        for i in 0..<count { try write(lines + "\n", paths.home.path + "/.claude/projects/\(Connectors.folderName(folder))/s/subagents/\(i).jsonl") }
    }

    @Test func findsProjectsThatNeverUseThem() throws {
        try agents(20, folder: root, Self.list)
        // The newest one connected late, so its first list has none.
        try agents(1, folder: root, #"{"type":"attachment","attachment":{"type":"deferred_tools_delta","addedNames":["Monitor"]}}"#)
        let found = Connectors(paths: paths).unused(in: [project])
        #expect(found.map(\.agents) == [20] && found.map(\.tools) == [2] && found[0].project == project)
        // Answers the same from what it remembers, and notices a later use.
        #expect(Connectors(paths: paths).unused(in: [project]) == found)
        try agents(1, folder: root, Self.list + "\n" + Self.call)
        #expect(Connectors(paths: paths).unused(in: [project]).isEmpty)
    }

    @Test func leavesProjectsAloneWhenUnsure() throws {
        try agents(19, folder: root, Self.list)
        #expect(Connectors(paths: paths).unused(in: [project]).isEmpty, "too few agents")
        try agents(20, folder: root, Self.list)
        try write("/elsewhere/copy/.git\n".replacingOccurrences(of: "/elsewhere", with: paths.home.path), root + "/.git/worktrees/copy/gitdir")
        #expect(Connectors(paths: paths).unused(in: [project]).count == 1)
        try agents(1, folder: paths.home.path + "/copy", Self.call)
        #expect(Connectors(paths: paths).unused(in: [project]).isEmpty, "a worktree used one")
    }

    @Test func noConnectorsNothingToTurnOff() throws {
        try agents(25, folder: root, #"{"type":"attachment","attachment":{"type":"deferred_tools_delta","addedNames":["Monitor"]}}"#)
        #expect(Connectors(paths: paths).unused(in: [project]).isEmpty)
    }

    @Test(arguments: ["{}", "{\n  \"model\": \"opus\"\n}\n", "{\"env\":{\"A\":\"}\"},\"permissions\":{\"allow\":[\"Bash(ls)\"]}}"])
    func keepsTheRestOfTheFile(_ old: String) throws {
        let file = root + "/.claude/settings.local.json"
        try write(old, file)
        try Connectors.turnOff(in: root)
        let now = try #require(Connectors.object(String(contentsOfFile: file, encoding: .utf8)))
        #expect(now[Connectors.key] as? Bool == true && now.count == Connectors.object(old)!.count + 1)
        try Connectors.turnOn(in: root)
        if old == "{}" { #expect(!FileManager.default.fileExists(atPath: file)) }
        else { #expect(try String(contentsOfFile: file, encoding: .utf8) == old) }
    }

    @Test func turnsOnAgainWhenItsTheLastLine() throws {
        let file = root + "/.claude/settings.local.json"
        try write("{\n  \"model\": \"opus\",\n  \"disableClaudeAiConnectors\": true\n}\n", file)
        try Connectors.turnOn(in: root)
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "{\n  \"model\": \"opus\"\n}\n")
    }

    @Test func refusesAFileItCantRead() throws {
        let file = root + "/.claude/settings.local.json"
        try write("{ not json", file)
        #expect(throws: AgentShiftError.self) { try Connectors.turnOff(in: root) }
        #expect(try String(contentsOfFile: file, encoding: .utf8) == "{ not json")
    }

    @Test func fixAndPutBackNeedNoPassword() throws {
        #expect(Shell.run("/usr/bin/git", ["init", "-q", root]).ok)
        let setup = Setup(paths: paths, sudo: "/usr/bin/false")
        try setup.turnOffConnectors([root])
        #expect(Connectors(paths: paths).isOff(in: root))
        #expect(Shell.run("/usr/bin/git", ["-C", root, "status", "--porcelain"]).output.isEmpty, "shows up as a change to commit")
        #expect(setup.undoList().map(\.id) == ["connectors"] && setup.undoList()[0].folders == [root])
        #expect(try Remote(paths: paths).putBack(["connectors"]).hasPrefix("Put back"))
        #expect(!Connectors(paths: paths).isOff(in: root) && setup.undoList().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root + "/.claude"))
    }

    @Test func readsUndoListsFromBefore() throws {
        let old = #"[{"id":"sleep","title":"Stays awake","date":"2026-12-26T10:00:00Z","commands":[["/usr/bin/pmset","-c","sleep","5"]]}]"#
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let list = try decoder.decode([SetupUndo].self, from: Data(old.utf8))
        #expect(list[0].needsPassword && list[0].folders == nil)
    }
}

@Suite struct ReleaseTests {
    private func feed(_ versions: [String]) -> Data {
        let items = versions.map { "<item><title>x</title><sparkle:version>\($0)</sparkle:version><sparkle:shortVersionString>\($0)</sparkle:shortVersionString></item>" }
        return Data("<?xml version=\"1.0\"?><rss xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\" version=\"2.0\"><channel>\(items.joined())</channel></rss>".utf8)
    }

    @Test func findsTheNewestVersion() {
        #expect(Release.newest(in: feed(["1.9.0", "1.10.0", "1.2.3"])) == "1.10.0")
        #expect(Release.newest(in: feed([])) == nil)
        #expect(Release.newest(in: Data("<html>Not found</html>".utf8)) == nil)
        #expect(Release.isNewer("1.0.1", than: "1.0.0"))
        #expect(!Release.isNewer("1.0.0", than: "1.0.0"))
        #expect(!Release.isNewer("1.9", than: "1.10"))
    }

    /// A copy someone built must never be replaced by a download.
    @Test func ownBuildsHaveNoFeed() throws {
        let app = try temporaryPaths().home.appending(path: "AgentShift.app"), info = app.appending(path: "Contents/Info.plist")
        try FileManager.default.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(NSDictionary(dictionary: ["CFBundleName": "AgentShift"]).write(to: info, atomically: true))
        #expect(Release.feed(app: app.path) == nil)
        try #require(NSDictionary(dictionary: ["SUFeedURL": "https://example.com/appcast.xml"]).write(to: info, atomically: true))
        #expect(Release.feed(app: app.path)?.host() == "example.com")
        #expect(Release.feed(app: nil) == nil)
    }
}
