import AppKit
import Foundation
import Testing
@testable import AgentShiftCore

/// Real macOS, but only ever touching throwaway apps these tests create.
/// Run with AGENTSHIFT_LIVE=1 swift test --filter LiveTests
private let live = ProcessInfo.processInfo.environment["AGENTSHIFT_LIVE"] == "1"

/// Hides every app outside `folder`, so your own apps can't be closed by a test.
private struct OnlyIn: AppControlling {
    let folder: String
    let system: SystemApps
    func runningApps(table: ProcessTable) async -> [RunningApp] {
        await system.runningApps(table: table).filter { $0.path.hasPrefix(folder) }
    }
    func isRunning(_ app: ClosedApp) async -> Bool { await system.isRunning(app) }
    func quit(_ app: RunningApp) async -> Bool { await system.quit(app) }
    func unload(_ job: LaunchJob) async -> Bool { await system.unload(job) }
    func reopen(_ app: ClosedApp) async -> Bool { await system.reopen(app) }
}

@Suite(.serialized, .enabled(if: live)) struct LiveTests {
    func makeApp(_ folder: String, _ name: String, _ id: String) throws -> String {
        let path = "\(folder)/\(name).app"
        #expect(Shell.run("/usr/bin/osacompile", ["-s", "-o", path, "-e", "on idle\nreturn 60\nend idle"]).ok)
        for args in [["-replace", "CFBundleIdentifier", "-string", id], ["-replace", "LSUIElement", "-bool", "YES"]] {
            #expect(Shell.run("/usr/bin/plutil", args + [path + "/Contents/Info.plist"]).ok)
        }
        #expect(Shell.run("/usr/bin/codesign", ["--force", "--deep", "-s", "-", path]).ok)
        return path
    }
    func pids(_ path: String) -> [Int32] { ProcessTable.current(details: false).all.values.filter { $0.path.hasPrefix(path + "/") }.map(\.pid) }
    func wait(_ what: String, _ test: () -> Bool) async throws {
        for _ in 0..<60 { if test() { return }; try await Task.sleep(for: .milliseconds(250)) }
        Issue.record("Timed out: \(what)")
    }

    @Test func closesAndReopensRealApps() async throws {
        let paths = try temporaryPaths(), folder = paths.home.path, tag = UUID().uuidString.prefix(8).lowercased()
        let plain = try makeApp(folder, "Plain", "test.agentshift.plain.\(tag)"), sticky = try makeApp(folder, "Sticky", "test.agentshift.sticky.\(tag)")
        let label = "test.agentshift.sticky.\(tag)", plist = folder + "/Library/LaunchAgents/\(label).plist"
        let binary = try #require(Bundle(path: sticky)?.executablePath)
        try FileManager.default.createDirectory(atPath: folder + "/Library/LaunchAgents", withIntermediateDirectories: true)
        let job: [String: Any] = ["Label": label, "ProgramArguments": [binary], "KeepAlive": true, "RunAtLoad": true, "ThrottleInterval": 1]
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: URL(filePath: plist))
        defer {
            Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
            for pid in pids(plain) + pids(sticky) { kill(pid, SIGKILL) }
            try? FileManager.default.removeItem(at: paths.home)
        }
        #expect(Shell.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", plist]).ok)
        #expect(Shell.run("/usr/bin/open", ["-g", plain]).ok)
        try await wait("test apps start") { !pids(plain).isEmpty && !pids(sticky).isEmpty }
        try await Task.sleep(for: .seconds(1.5))

        let modes = ModeSwitcher(paths: paths, apps: OnlyIn(folder: folder, system: SystemApps(paths: paths)), tweaks: FakeTweaks())
        let on = try await modes.enterAgentMode()
        #expect(Set(on.changed) == ["Plain", "Sticky"], "\(on)")
        #expect(try modes.session()?.closed.first { $0.name == "Sticky" }?.jobUnloaded == true)
        // The self-restarting app must stay closed.
        try await Task.sleep(for: .seconds(3))
        #expect(pids(plain).isEmpty && pids(sticky).isEmpty)

        let off = try await modes.returnToNormal()
        #expect(Set(off.changed) == ["Plain", "Sticky"] && off.problems.isEmpty, "\(off)")
        try await wait("test apps return") { !pids(plain).isEmpty && !pids(sticky).isEmpty }
        #expect(Shell.run("/bin/launchctl", ["print", "gui/\(getuid())/\(label)"]).ok)
        #expect(pids(sticky).count == 1)
    }

    /// The number the app shows has to match what macOS itself gets back.
    @Test func freedMemoryIsReallyFree() async throws {
        let paths = try temporaryPaths(), folder = paths.home.path, app = folder + "/Hungry.app", id = "test.agentshift.hungry.\(UUID().uuidString.prefix(8).lowercased())"
        try FileManager.default.createDirectory(atPath: app + "/Contents/MacOS", withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleExecutable": "Hungry", "CFBundlePackageType": "APPL", "LSUIElement": true]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: URL(filePath: app + "/Contents/Info.plist"))
        // 1.5 GB that can't be compressed, and about half of one core.
        try """
        import AppKit
        let size = 1_536 * 1_048_576, block = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16384)
        arc4random_buf(block, size)
        Thread.detachNewThread { while true { let end = Date().addingTimeInterval(0.05); while Date() < end {}; usleep(50_000) } }
        NSApplication.shared.run()
        """.write(toFile: folder + "/main.swift", atomically: true, encoding: .utf8)
        #expect(Shell.run("/usr/bin/xcrun", ["swiftc", "-O", folder + "/main.swift", "-o", app + "/Contents/MacOS/Hungry"], timeout: 60).ok)
        defer { for pid in pids(app) { kill(pid, SIGKILL) }; try? FileManager.default.removeItem(at: paths.home) }
        #expect(Shell.run("/usr/bin/open", ["-g", app]).ok)
        let wanted: Int64 = 1_536 * 1_048_576
        try await wait("the app fills its memory") { ProcessTable.current(details: false).all.values.contains { $0.path.hasPrefix(app) && $0.memory > wanted } }
        try await Task.sleep(for: .seconds(1))

        let modes = ModeSwitcher(paths: paths, apps: OnlyIn(folder: folder, system: SystemApps(paths: paths)), tweaks: FakeTweaks())
        let look = ProcessTable.current(details: false)
        try await Task.sleep(for: .seconds(2))
        let used = MachineSampler().sample().memoryUsed
        let freed = try await modes.enterAgentMode(since: look).freed
        try await Task.sleep(for: .seconds(1))
        let real = used - MachineSampler().sample().memoryUsed
        print("freed: says \(Format.memory(freed.memory)), macOS got back \(Format.memory(real)), processor \(Int(freed.cpuPercent))% of a core")
        #expect(abs(Double(freed.memory - real)) < Double(wanted) * 0.25)
        #expect((35...65).contains(freed.cpuPercent))
        for app in try modes.session()?.closed ?? [] { #expect(app.memory ?? 0 > wanted) }
    }

    @Test func findsAndStopsARealLeftover() async throws {
        let paths = try temporaryPaths(), folder = paths.home.path
        defer { try? FileManager.default.removeItem(at: paths.home) }
        // An orphan: the shell that starts it exits straight away.
        let start = Shell.run("/bin/sh", ["-c", "cd '\(folder)' && (nohup /usr/bin/python3 -m http.server 0 --bind 127.0.0.1 >/dev/null 2>&1 & echo $!)"])
        let pid = try #require(Int32(start.output.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(pid, SIGKILL) }
        var found: Leftovers.Found?
        for _ in 0..<40 where found == nil {
            try await Task.sleep(for: .milliseconds(250))
            found = Leftovers.find(.init(t3: T3Snapshot(state: .notRunning), table: .current()), home: folder, minimumAge: 0).first { $0.root.pid == pid }
        }
        let leftover = try #require(found)
        #expect(leftover.kind == .devServer)
        let item = CleanupItem(id: "x", category: .processes, title: "x", detail: "", bytes: 0, safety: .review, action: .stop(ProcRef(pid: pid, started: leftover.root.started)))
        let r = try await Cleaner(paths: paths).clean([item])
        #expect(r.cleaned.count == 1, "\(r.skipped.map(\.reason))")
        #expect(!ProcessTable.isAlive(pid))
    }

    @Test func readsThisMac() async throws {
        let table = ProcessTable.current(), me = try #require(table.all[getpid()])
        #expect(me.memory > 1_000_000 && me.cpuSeconds > 0 && !me.arguments.isEmpty && me.cwd != nil)
        #expect(abs(me.started.timeIntervalSinceNow) < 3600)
        let sampler = MachineSampler()
        _ = sampler.sample()
        try await Task.sleep(for: .milliseconds(400))
        let s = sampler.sample()
        #expect((0...100).contains(s.cpuPercent) && s.memoryUsed > 0 && s.memoryUsed < s.memoryTotal && s.diskFree < s.diskTotal)
    }

    /// Reads everything agents ever left on this Mac, so odd entries from older versions get a turn too.
    @Test func readsRealHistory() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let history = History(paths: Paths(home: FileManager.default.homeDirectoryForCurrentUser, support: home))
        let digests = history.read(since: .distantPast), codex = history.found(since: .distantPast).filter(\.isCodex).count
        let calls = digests.flatMap(\.calls)
        print("history: \(digests.count) files, \(codex) from Codex, \(calls.count) commands, \(digests.count { $0.folder.isEmpty && !$0.calls.isEmpty }) without a folder")
        #expect(calls.allSatisfy { $0.own >= 0 && $0.own <= History.longest && $0.own <= $0.end - $0.start + 0.01 })
        #expect(digests.allSatisfy { d in d.calls.allSatisfy { $0.steps.allSatisfy(d.names.indices.contains) } })
        #expect(digests.allSatisfy { $0.thinking.values.allSatisfy { $0 >= 0 } })
        #expect(history.read(since: .distantPast).count == digests.count)
    }

    @Test func everythingToFixIsAButtonOrSteps() async {
        let checks = await Setup(paths: .standard).checks(preferences: Preferences())
        for check in checks where check.status == .attention {
            #expect(check.fix != nil, "\(check.id) says nothing about how to fix it")
            #expect(check.isAutomatic != !check.steps.isEmpty, "\(check.id)")
            #expect(SetupCheck.problems[check.id] != nil, "\(check.id) has no headline")
        }
    }

    /// Gets a real code from GitHub, then cancels. Nobody enters it, so nothing changes there. The home folder is a throwaway one.
    @Test func gitHubReallyGivesACode() async throws {
        let paths = try temporaryPaths()
        guard let gh = Shell.find("gh"), Shell.run(gh, ["auth", "status"]).ok else { return }
        try write("[gpg]\n\tformat = ssh\n[gpg \"ssh\"]\n\tprogram = /x/1Password/op-ssh-sign\n", paths.home.path + "/.gitconfig")
        let codes = AsyncStream.makeStream(of: GitHubKey.Step.self), maker = GitHubKey(paths: paths, tools: .init(gh: gh))
        let work = Task.detached { try maker.setUp(projects: []) { codes.continuation.yield($0) } }
        let limit = Task { try await Task.sleep(for: .seconds(30)); codes.continuation.finish() }
        var found = false
        for await step in codes.stream { if case .approve(let code, let page) = step { found = code.count == 9 && page.absoluteString == "https://github.com/login/device"; break } }
        limit.cancel(); work.cancel()
        #expect(found)
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(try String(contentsOfFile: paths.home.path + "/.gitconfig", encoding: .utf8).contains("op-ssh-sign") && Setup(paths: paths).undoList().isEmpty)
    }
}
