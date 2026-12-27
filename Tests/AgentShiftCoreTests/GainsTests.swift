import Foundation
import Testing
@testable import AgentShiftCore

struct GainsTests {
    let mb: Int64 = 1024 * 1024
    func big(_ id: String, _ memory: Int64, _ processes: [Int32]) -> RunningApp {
        var a = app(id, pid: processes[0])
        a.memory = memory * mb
        a.processes = processes
        return a
    }
    func table(_ at: Double, _ cpu: [Int32: Double], memory: Int64 = 0) -> ProcessTable {
        ProcessTable(cpu.map { ProcInfo(pid: $0.key, parent: 1, path: "/Applications/x.app/\($0.key)", memory: memory, cpuSeconds: $0.value) }, takenAt: Date(timeIntervalSince1970: at))
    }

    @Test func addsUpWhatClosedAppsUsed() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([big("a", 300, [10, 11]), big("b", 700, [20]), big("com.1password.1password", 90, [30])])
        // Over ten seconds, a and its helper use 1 + 2 seconds, b uses 4 and 1Password 5.
        let before = table(0, [10: 5, 11: 5, 20: 5, 30: 5]), now = table(10, [10: 6, 11: 7, 20: 9, 30: 10])
        let modes = ModeSwitcher(paths: paths, apps: apps, tweaks: FakeTweaks(), readTable: { now })
        let seen = Seen()
        let result = try await modes.enterAgentMode(since: before) { seen.add($0, $1) }
        #expect(result.freed.memory == 1000 * mb)
        #expect(abs(result.freed.cpuPercent - 70) < 0.01)
        #expect(result.freed.processor(cores: 14) == 5)
        #expect(result.freed.processor(cores: 1000) == nil)
        // The number climbs, one app at a time.
        #expect(seen.list.map(\.0) == ["a", "b"] && seen.list.map(\.1.memory) == [0, 300 * mb])
        #expect(Freed(try modes.session()?.closed ?? []) == result.freed)
        #expect(ActivityLog(paths: paths).recent().first?.detail.contains("Freed 1000 MB of memory") == true || ActivityLog(paths: paths).recent().first?.detail.contains("Freed 1 GB of memory") == true)
        #expect(Remote.text(result).contains("Freed "))
        // Opening one again takes its part back.
        #expect(try await modes.reopen("b"))
        #expect(Freed(try modes.session()?.closed ?? []).memory == 300 * mb)
    }

    @Test func anAppThatStaysOpenFreesNothing() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([big("a", 300, [10])])
        apps.stubborn = ["a"]
        let modes = ModeSwitcher(paths: paths, apps: apps, tweaks: FakeTweaks(), readTable: { ProcessTable([]) })
        let result = try await modes.enterAgentMode()
        #expect(result.freed == Freed() && result.freed.text == nil && !Remote.text(result).contains("Freed"))
    }

    @Test func aHelperThatStaysIsntCounted() async throws {
        let paths = try temporaryPaths(), apps = FakeApps([big("a", 300, [10, 11])]), quit = Seen(), mb = mb
        apps.beforeQuit = { _ in quit.add("a", Freed()) }
        func p(_ pid: Int32, _ memory: Int64) -> ProcInfo { ProcInfo(pid: pid, parent: 1, path: "/Applications/a.app/x", memory: memory * mb) }
        let open = ProcessTable([p(10, 200), p(11, 100)]), after = ProcessTable([p(11, 100)])
        let modes = ModeSwitcher(paths: paths, apps: apps, tweaks: FakeTweaks(), readTable: { quit.list.isEmpty ? open : after })
        #expect(try await modes.enterAgentMode().freed.memory == 200 * mb)
    }

    @Test func readsSessionsFromBefore() throws {
        let old = #"{"bootTime":"2026-12-26T21:34:35Z","startedAt":"2026-12-27T10:00:00Z","finished":true,"stayedOpen":[],"tweaks":[],"closed":[{"bundleID":"a","hidden":true,"jobUnloaded":false,"name":"A","path":"/A.app"}]}"#
        let session = try Store.decoder.decode(AgentSession.self, from: Data(old.utf8))
        #expect(session.tally == nil && Freed(session.closed).text == nil)
        #expect(ShiftEffect.list(Preferences(), session: session, jobs: .init(), power: PowerState(), name: "M").allSatisfy { $0.result != nil })
    }

    @Test func countsHeavyJobsPastMidnight() throws {
        let paths = try temporaryPaths(), turns = Turns(paths: paths, limit: 1), day = Date(timeIntervalSince1970: 1_800_000_000), next = day.addingTimeInterval(90_000)
        try FileManager.default.createDirectory(at: turns.folder, withIntermediateDirectories: true)
        // Saved by an older version.
        try Data(#"{"day":"\#(Turns.day(day))","jobs":4,"waited":1}"#.utf8).write(to: turns.folder.appending(path: "today.json"))
        #expect(turns.today(day).allJobs == 4)
        turns.count(waited: true, now: day); turns.count(waited: false, now: next)
        let today = turns.today(next)
        #expect(today.jobs == 1 && today.waited == 0 && today.allJobs == 6 && today.allWaited == 2)
        var session = AgentSession(startedAt: day, bootTime: day)
        session.tally = ShiftTally(jobsBefore: 4, waitedBefore: 1)
        let list = ShiftEffect.list(Preferences(), session: session, jobs: today, power: PowerState(), name: "M")
        #expect(list.first { $0.what.contains("take turns") }?.result == "2 so far, 1 waited")
    }

    @Test func saysWhatCameOfAShift() async throws {
        let paths = try temporaryPaths(), modes = ModeSwitcher(paths: paths, apps: FakeApps([]), tweaks: FakeTweaks(), readTable: { ProcessTable([]) })
        func item(_ id: String, _ category: CleanupItem.Category, _ bytes: Int64) -> CleanupItem {
            CleanupItem(id: id, category: category, title: id, detail: "", bytes: bytes, safety: .safe, action: .emptyCache("/x"))
        }
        let result = CleanupResult(cleaned: [item("a", .processes, 200 * mb), item("b", .processes, 140 * mb), item("c", .caches, 3_000_000_000)], diskFreed: 3_000_000_000)
        try modes.note(result)
        #expect(try modes.session() == nil)
        _ = try await modes.enterAgentMode()
        try modes.note(result)
        var p = Preferences()
        p.cleanWhenLow = true
        var session = try #require(try modes.session())
        session.tally?.photoPercent = 230
        session.paused = [PausedJob(pid: 1, started: Date(), name: "Photo analysis")]
        // Photo analysis counts while it's paused, and not after.
        #expect(Freed([], pausedPercent: session.pausedPercent).processor(cores: 10) == 23)
        #expect(Freed([], pausedPercent: 500).text == "\(Freed([], pausedPercent: 500).processor ?? 0)% of the processor")
        var continued = session
        continued.paused = nil
        #expect(continued.pausedPercent == 0)
        func results(_ power: PowerState) -> [String?] { ShiftEffect.list(p, session: session, jobs: .init(), power: power, name: "M").map(\.result) }
        let half = 2.3.formatted(.number.precision(.fractionLength(0...1)))
        #expect(results(PowerState()) == ["On", "None yet", "2 stopped, 340 MB", "Paused, it used \(half) cores", "3 GB cleaned", "On"])
        #expect(results(PowerState(hasBattery: true, onBattery: true, percent: 10)).first == "Off, the battery is low")
        #expect(ShiftEffect.list(p, session: nil, jobs: .init(), power: PowerState(), name: "M").allSatisfy { $0.result == nil })
        p.takeTurns = false; p.stopLeftovers = false
        #expect(results(PowerState()).count == 4)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(String, Freed)] = []
    var list: [(String, Freed)] { lock.withLock { items } }
    func add(_ name: String, _ freed: Freed) { lock.withLock { items.append((name, freed)) } }
}
